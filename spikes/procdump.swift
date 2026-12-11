import CoreAudio
import Foundation

func prop<T>(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector, _ def: T) -> T {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var v = def; var size = UInt32(MemoryLayout<T>.size)
    let st = AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &v)
    return st == noErr ? v : def
}
func str(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String {
    var addr = AudioObjectPropertyAddress(mSelector: sel, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var cf: Unmanaged<CFString>? = nil; var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
    guard AudioObjectGetPropertyData(obj, &addr, 0, nil, &size, &cf) == noErr, let s = cf else { return "?" }
    return s.takeRetainedValue() as String
}
func processes() -> [AudioObjectID] {
    var addr = AudioObjectPropertyAddress(mSelector: kAudioHardwarePropertyProcessObjectList, mScope: kAudioObjectPropertyScopeGlobal, mElement: kAudioObjectPropertyElementMain)
    var size: UInt32 = 0
    AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size)
    var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
    AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &addr, 0, nil, &size, &ids)
    return ids
}
let loop = CommandLine.arguments.contains("--watch")
repeat {
    let ts = ISO8601DateFormatter().string(from: Date())
    for p in processes() {
        let inp: UInt32 = prop(p, kAudioProcessPropertyIsRunningInput, 0)
        let out: UInt32 = prop(p, kAudioProcessPropertyIsRunningOutput, 0)
        let pid: pid_t = prop(p, kAudioProcessPropertyPID, 0)
        if loop && inp == 0 && out == 0 { continue }
        print("\(ts) pid=\(pid) in=\(inp) out=\(out) \(str(p, kAudioProcessPropertyBundleID))")
    }
    if loop { print("--"); Thread.sleep(forTimeInterval: 2) }
} while loop
