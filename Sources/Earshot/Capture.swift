import AVFAudio
import CoreAudio
import Foundation

/// Runs `body` on the main thread, synchronously. Capture start, stop and rebuild all go through here,
/// so a device-change rebuild can never interleave with a stop.
func onMain<T>(_ body: () throws -> T) rethrows -> T {
    if Thread.isMainThread { return try body() }
    return try DispatchQueue.main.sync(execute: body)
}

/// Seconds for a mach host time.
func hostSeconds(_ host: UInt64) -> Double { AVAudioTime.seconds(forHostTime: host) }

struct TrackActivity {
    var buffer: Date?
    var signal: Date?
    var audible: Date?

    mutating func observe(peak: Float, at time: Date) {
        buffer = time
        if peak > 0 { signal = time }
        if peak > 0.01 { audible = time }
    }

    func silentInput(since start: Date, now: Date) -> Bool {
        now.timeIntervalSince(signal ?? start) >= 5
    }
}

// MARK: - TrackWriter

/// Writes one track (your mic, or the call audio) as 16 kHz mono 16-bit CAF.
/// Each buffer is placed by its capture timestamp relative to the session's start, padding silence
/// for gaps, so both tracks stay aligned even across device switches. CAF keeps what was written if the app dies.
final class TrackWriter {
    static let sampleRate: Double = 16_000
    static let outFormat = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: sampleRate, channels: 1, interleaved: false)!

    let url: URL
    private let startHost: UInt64
    private let q: DispatchQueue
    private var file: AVAudioFile?
    private var converter: AVAudioConverter?
    private var converterInput: AVAudioFormat?
    private var framesWritten: AVAudioFramePosition = 0
    private var activity = TrackActivity()
    var recent: TrackActivity { q.sync { activity } }
    private var peak: Float = 0
    private var loggedError = false

    // Hold undecided audio in memory only. The writer queue owns the limit,
    // the pending frames and the file, including across device changes.
    private var limit: AVAudioFramePosition = .max
    private var held: [(position: AVAudioFramePosition, buffer: AVAudioPCMBuffer)] = []

    init(url: URL, startHost: UInt64, allowSeconds: Double? = nil) throws {
        if let allowSeconds { limit = AVAudioFramePosition(max(0, allowSeconds) * Self.sampleRate) }
        self.url = url
        self.startHost = startHost
        self.q = DispatchQueue(label: "earshot.writer.\(url.lastPathComponent)", qos: .userInitiated)
        file = try AVAudioFile(forWriting: url,
                               settings: [AVFormatIDKey: kAudioFormatLinearPCM,
                                          AVSampleRateKey: Self.sampleRate,
                                          AVNumberOfChannelsKey: 1,
                                          AVLinearPCMBitDepthKey: 16,
                                          AVLinearPCMIsFloatKey: false,
                                          AVLinearPCMIsBigEndianKey: false],
                               commonFormat: .pcmFormatFloat32,
                               interleaved: false)
    }

    var seconds: Double { q.sync { Double(framesWritten) / Self.sampleRate } }
    var peakLevel: Float { q.sync { peak } }

    /// Called from audio threads with the host time of the buffer's first frame (0 if unknown).
    func append(_ buffer: AVAudioPCMBuffer, hostTime: UInt64) {
        guard buffer.frameLength > 0, let copy = Self.copy(buffer) else { return }
        let duration = Double(buffer.frameLength) / buffer.format.sampleRate
        let startSec = hostTime > 0 ? hostSeconds(hostTime) - hostSeconds(startHost)
                                    : hostSeconds(mach_absolute_time()) - hostSeconds(startHost) - duration
        q.async { self.write(copy, at: startSec) }
    }

    /// The deadline only moves forward. A nil limit authorizes the entire recording.
    func allow(through seconds: Double?) {
        q.sync {
            let next = seconds.map { AVAudioFramePosition(max(0, $0) * Self.sampleRate) } ?? .max
            guard next > limit else { return }
            limit = next
            drain(final: false)
        }
    }

    private func drain(final: Bool) {
        var consumed = 0
        for (position, buf) in held {
            let available = limit - max(position, framesWritten)
            guard available > 0 else { break }
            if AVAudioFramePosition(buf.frameLength) > available {
                guard final else { break }
                buf.frameLength = AVAudioFrameCount(available)
            }
            commit(buf, at: position)
            consumed += 1
        }
        if final { held.removeAll() }
        else if consumed > 0 { held.removeFirst(consumed) }
    }

    func close() {
        q.sync {
            drain(final: true)
            file?.close()
            file = nil
        }
    }

    private func write(_ buf: AVAudioPCMBuffer, at startSec: Double) {
        guard file != nil else { return }
        if converterInput != buf.format {
            converter = AVAudioConverter(from: buf.format, to: Self.outFormat)
            converterInput = buf.format
        }
        guard let converter else { return }
        let ratio = Self.sampleRate / buf.format.sampleRate
        let capacity = AVAudioFrameCount(Double(buf.frameLength) * ratio + 1024)
        guard let out = AVAudioPCMBuffer(pcmFormat: Self.outFormat, frameCapacity: capacity) else { return }
        var fed = false
        var err: NSError?
        converter.convert(to: out, error: &err) { _, status in
            if fed { status.pointee = .noDataNow; return nil }
            fed = true
            status.pointee = .haveData
            return buf
        }
        if let err { logOnce("convert error: \(err)"); return }

        let expected = AVAudioFramePosition(max(0, startSec) * Self.sampleRate)
        if let ch = out.floatChannelData?[0] {
            var level: Float = 0
            for i in 0..<Int(out.frameLength) { level = max(level, abs(ch[i])) }
            peak = max(peak, level)
            activity.observe(peak: level, at: Date())
        }
        if !held.isEmpty || max(expected, framesWritten) + AVAudioFramePosition(out.frameLength) > limit {
            if out.frameLength > 0, let compact = Self.copy(out) { held.append((expected, compact)) }
            return
        }
        commit(out, at: expected)
    }

    private func commit(_ out: AVAudioPCMBuffer, at expected: AVAudioFramePosition) {
        guard let file else { return }
        if expected - framesWritten > AVAudioFramePosition(Self.sampleRate * 0.25) {
            writeSilence(frames: expected - framesWritten, to: file)
        }
        do {
            try file.write(from: out)
            framesWritten += AVAudioFramePosition(out.frameLength)
        } catch {
            logOnce("write error: code \((error as NSError).code)")
        }
    }

    private func logOnce(_ s: String) {
        guard !loggedError else { return }
        loggedError = true
        Log.info("\(url.lastPathComponent) \(s)")
    }

    private func writeSilence(frames: AVAudioFramePosition, to file: AVAudioFile) {
        var remaining = frames
        while remaining > 0 {
            let n = AVAudioFrameCount(min(remaining, 16_000))
            guard let s = AVAudioPCMBuffer(pcmFormat: Self.outFormat, frameCapacity: n) else { return }
            s.frameLength = n
            if let ch = s.floatChannelData?[0] { ch.update(repeating: 0, count: Int(n)) }
            do { try file.write(from: s) } catch { return }
            framesWritten += AVAudioFramePosition(n)
            remaining -= AVAudioFramePosition(n)
        }
    }

    static func copy(_ src: AVAudioPCMBuffer) -> AVAudioPCMBuffer? {
        guard let dst = AVAudioPCMBuffer(pcmFormat: src.format, frameCapacity: src.frameLength) else { return nil }
        dst.frameLength = src.frameLength
        let s = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: src.audioBufferList))
        let d = UnsafeMutableAudioBufferListPointer(dst.mutableAudioBufferList)
        for i in 0..<min(s.count, d.count) {
            guard let sp = s[i].mData, let dp = d[i].mData else { continue }
            let n = min(s[i].mDataByteSize, d[i].mDataByteSize)
            memcpy(dp, sp, Int(n))
            d[i].mDataByteSize = n
        }
        return dst
    }
}

// MARK: - Mic

/// Your side of the call, from the default input device. Restarts itself when the device changes (AirPods etc).
final class MicCapture {
    private let engine = AVAudioEngine()
    private let onBuffer: (AVAudioPCMBuffer, UInt64) -> Void
    private var observer: NSObjectProtocol?
    private var tappedInput: AVAudioInputNode?
    private var stopped = false

    init(onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) {
        self.onBuffer = onBuffer
    }

    func start() throws {
        try onMain {
            do { try installAndStart() } catch { stop(); throw error }
            observer = NotificationCenter.default.addObserver(forName: .AVAudioEngineConfigurationChange,
                                                              object: engine, queue: .main) { [weak self] _ in
                guard let self, !self.stopped else { return }
                Log.info("mic device changed, restarting mic capture")
                self.engine.stop()
                do { try self.installAndStart() } catch { Log.info("mic restart failed: code \((error as NSError).code)") }
            }
        }
    }

    private func installAndStart() throws {
        guard let device = CA.u32(CA.system, kAudioHardwarePropertyDefaultInputDevice), device != kAudioObjectUnknown else {
            throw NSError(domain: "Earshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "no input device"])
        }
        let input = engine.inputNode
        let fmt = input.outputFormat(forBus: 0)
        guard fmt.sampleRate > 0, fmt.channelCount > 0 else {
            throw NSError(domain: "Earshot", code: 1, userInfo: [NSLocalizedDescriptionKey: "no input device"])
        }
        tappedInput?.removeTap(onBus: 0)
        tappedInput = input
        input.installTap(onBus: 0, bufferSize: 4096, format: fmt) { [weak self] buf, when in
            self?.onBuffer(buf, when.isHostTimeValid ? when.hostTime : 0)
        }
        engine.prepare()
        try engine.start()
    }

    func stop() {
        onMain {
            stopped = true
            if let observer { NotificationCenter.default.removeObserver(observer) }
            observer = nil
            tappedInput?.removeTap(onBus: 0)
            tappedInput = nil
            engine.stop()
        }
    }
}

// MARK: - System audio (the other side of the call)

/// Captures what the Mac plays (the other people on the call) through a Core Audio process tap.
/// Needs the "System Audio Recording Only" permission.
final class SystemAudioCapture {
    enum Target {
        case everythingExceptMe(muted: Bool = false)   // muted only in the self-test
        case caller([AudioObjectID])
        case process(AudioObjectID, muted: Bool)       // self-test: tap one process so nothing plays out loud
    }

    private let target: Target
    private let onBuffer: (AVAudioPCMBuffer, UInt64) -> Void
    private let ioQueue = DispatchQueue(label: "earshot.tap", qos: .userInitiated)
    private var tapID = AudioObjectID(kAudioObjectUnknown)
    private var aggID = AudioObjectID(kAudioObjectUnknown)
    private var procID: AudioDeviceIOProcID?
    var running: Bool { procID != nil }
    private var outputListener: AudioObjectPropertyListenerBlock?
    private var stopped = false
    private let counterLock = NSLock()
    private var _callbacks = 0
    var callbacks: Int { counterLock.withLock { _callbacks } }

    init(target: Target = .everythingExceptMe(), onBuffer: @escaping (AVAudioPCMBuffer, UInt64) -> Void) {
        self.target = target
        self.onBuffer = onBuffer
    }

    func start() throws {
        try onMain {
            stopped = false
            try build()
            if case .process = target { return }
            do {
                var a = CA.addr(kAudioHardwarePropertyDefaultOutputDevice)
                let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
                    // Delivered on the main queue, same as start/stop, so no interleaving.
                    guard let self, !self.stopped else { return }
                    Log.info("output device changed, rebuilding call audio capture")
                    self.teardown()
                    do { try self.build() } catch { Log.info("rebuild failed: code \((error as NSError).code)") }
                }
                outputListener = block
                AudioObjectAddPropertyListenerBlock(CA.system, &a, DispatchQueue.main, block)
            }
        }
    }

    func stop() {
        onMain {
            stopped = true
            if let block = outputListener {
                var a = CA.addr(kAudioHardwarePropertyDefaultOutputDevice)
                AudioObjectRemovePropertyListenerBlock(CA.system, &a, DispatchQueue.main, block)
                outputListener = nil
            }
            teardown()
        }
    }

    private func fail(_ what: String, _ st: OSStatus) -> NSError {
        NSError(domain: "Earshot", code: Int(st), userInfo: [NSLocalizedDescriptionKey: "\(what) failed (\(st))"])
    }

    private func build() throws {
        let desc: CATapDescription
        switch target {
        case .everythingExceptMe(let muted):
            let me = CA.processObject(pid: getpid()).map { [$0] } ?? []
            desc = CATapDescription(stereoGlobalTapButExcludeProcesses: me)
            desc.muteBehavior = muted ? .muted : .unmuted
        case .caller(let objects):
            desc = CATapDescription(stereoMixdownOfProcesses: objects)
            desc.muteBehavior = .unmuted
        case .process(let obj, let muted):
            desc = CATapDescription(stereoMixdownOfProcesses: [obj])
            desc.muteBehavior = muted ? .muted : .unmuted
        }
        desc.uuid = UUID()
        desc.name = "Earshot"
        desc.isPrivate = true

        var tap = AudioObjectID(kAudioObjectUnknown)
        var st = AudioHardwareCreateProcessTap(desc, &tap)
        guard st == noErr else { throw fail("create tap", st) }
        tapID = tap

        guard let outDev = CA.defaultOutputDevice(), let outUID = CA.deviceUID(outDev) else {
            teardown(); throw fail("find output device", -1)
        }
        let aggDesc: [String: Any] = [
            kAudioAggregateDeviceNameKey: "Earshot Capture",
            kAudioAggregateDeviceUIDKey: UUID().uuidString,
            kAudioAggregateDeviceMainSubDeviceKey: outUID,
            kAudioAggregateDeviceIsPrivateKey: true,
            kAudioAggregateDeviceIsStackedKey: false,
            kAudioAggregateDeviceTapAutoStartKey: true,
            kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: outUID]],
            kAudioAggregateDeviceTapListKey: [[kAudioSubTapDriftCompensationKey: true,
                                               kAudioSubTapUIDKey: desc.uuid.uuidString]],
        ]
        var agg = AudioObjectID(kAudioObjectUnknown)
        st = AudioHardwareCreateAggregateDevice(aggDesc as CFDictionary, &agg)
        guard st == noErr else { teardown(); throw fail("create aggregate device", st) }
        aggID = agg

        var asbd = AudioStreamBasicDescription()
        var size = UInt32(MemoryLayout<AudioStreamBasicDescription>.size)
        var fa = CA.addr(kAudioTapPropertyFormat)
        st = AudioObjectGetPropertyData(tapID, &fa, 0, nil, &size, &asbd)
        guard st == noErr, let format = AVAudioFormat(streamDescription: &asbd) else {
            teardown(); throw fail("read tap format", st)
        }

        // If the output device also has a mic (AirPods, USB interfaces), its input streams come first
        // in the aggregate's input list. The tap's buffers are the last ones, so take only those.
        let tapBuffers = format.isInterleaved ? 1 : Int(format.channelCount)
        let scratch = AudioBufferList.allocate(maximumBuffers: tapBuffers)
        var loggedLayout = false
        var proc: AudioDeviceIOProcID?
        st = AudioDeviceCreateIOProcIDWithBlock(&proc, aggID, ioQueue) { [weak self] _, inData, inTime, _, _ in
            guard let self else { return }
            let all = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: inData))
            guard all.count >= tapBuffers else { return }
            if !loggedLayout {
                loggedLayout = true
                Log.info("call audio: \(all.count) input buffers, using last \(tapBuffers)")
            }
            for i in 0..<tapBuffers { scratch[i] = all[all.count - tapBuffers + i] }
            guard let buf = AVAudioPCMBuffer(pcmFormat: format, bufferListNoCopy: scratch.unsafePointer, deallocator: nil) else { return }
            self.counterLock.withLock { self._callbacks += 1 }
            let t = inTime.pointee
            self.onBuffer(buf, t.mFlags.contains(.hostTimeValid) ? t.mHostTime : 0)
        }
        guard st == noErr, let proc else { scratch.unsafeMutablePointer.deallocate(); teardown(); throw fail("create IO proc", st) }
        procID = proc
        scratchLists.append(scratch)
        st = AudioDeviceStart(aggID, proc)
        guard st == noErr else { teardown(); throw fail("start capture", st) }
    }

    private var scratchLists: [UnsafeMutableAudioBufferListPointer] = []

    private func teardown() {
        if aggID != kAudioObjectUnknown {
            if let procID {
                AudioDeviceStop(aggID, procID)
                AudioDeviceDestroyIOProcID(aggID, procID)   // waits for any in-flight callback
            }
            AudioHardwareDestroyAggregateDevice(aggID)
        }
        if tapID != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tapID) }
        for s in scratchLists { s.unsafeMutablePointer.deallocate() }
        scratchLists.removeAll()
        procID = nil
        aggID = AudioObjectID(kAudioObjectUnknown)
        tapID = AudioObjectID(kAudioObjectUnknown)
    }
}

/// The global recording tap cannot tell a quiet meeting from another app
/// playing music. This separate level meter never writes or copies audio.
final class CallerMeter {
    private var tap: SystemAudioCapture?
    private var ids: [AudioObjectID] = []
    private let lock = NSLock()
    private var sound: Date?
    var lastSound: Date? { lock.withLock { sound } }

    func follow(_ objects: [AudioObjectID]) {
        guard objects != ids || (!objects.isEmpty && tap?.running != true) else { return }
        stop()
        ids = objects
        guard !objects.isEmpty else { return }
        let next = SystemAudioCapture(target: .caller(objects)) { [weak self] buffer, _ in
            self?.observe(buffer, at: Date())
        }
        do { try next.start(); tap = next }
        catch { Log.info("caller level unavailable: code \((error as NSError).code)") }
    }

    func observe(_ buffer: AVAudioPCMBuffer, at now: Date) {
        guard Self.audible(buffer) else { return }
        lock.withLock { sound = now }
    }

    static func audible(_ buffer: AVAudioPCMBuffer) -> Bool {
        guard let data = buffer.floatChannelData else { return false }
        let channels = Int(buffer.format.channelCount)
        let frames = Int(buffer.frameLength)
        for c in 0..<(buffer.format.isInterleaved ? 1 : channels) {
            let samples = UnsafeBufferPointer(start: data[c], count: buffer.format.isInterleaved ? frames * channels : frames)
            if samples.contains(where: { abs($0) > 0.01 }) { return true }
        }
        return false
    }

    func stop() {
        tap?.stop()
        tap = nil
        ids = []
    }
}
