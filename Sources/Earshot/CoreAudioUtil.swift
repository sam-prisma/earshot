import CoreAudio
import Foundation

/// One process that Core Audio knows about, with whether it is using the mic or speakers right now.
struct AudioProc {
    let object: AudioObjectID
    let pid: pid_t
    let bundleID: String
    let input: Bool
    let output: Bool
}

enum CA {
    static let system = AudioObjectID(kAudioObjectSystemObject)

    static func addr(_ sel: AudioObjectPropertySelector,
                     _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: sel, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }

    static func u32(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> UInt32? {
        var a = addr(sel)
        var v: UInt32 = 0
        var size = UInt32(MemoryLayout<UInt32>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func pid(_ obj: AudioObjectID) -> pid_t? {
        var a = addr(kAudioProcessPropertyPID)
        var v: pid_t = 0
        var size = UInt32(MemoryLayout<pid_t>.size)
        return AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &v) == noErr ? v : nil
    }

    static func string(_ obj: AudioObjectID, _ sel: AudioObjectPropertySelector) -> String? {
        var a = addr(sel)
        var cf: Unmanaged<CFString>?
        var size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(obj, &a, 0, nil, &size, &cf) == noErr, let s = cf else { return nil }
        return s.takeRetainedValue() as String
    }

    static func processObjects() -> [AudioObjectID] {
        var a = addr(kAudioHardwarePropertyProcessObjectList)
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(system, &a, 0, nil, &size) == noErr, size > 0 else { return [] }
        var ids = [AudioObjectID](repeating: 0, count: Int(size) / MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(system, &a, 0, nil, &size, &ids) == noErr else { return [] }
        return ids
    }

    static func snapshot() -> [AudioProc] {
        processObjects().compactMap { obj in
            guard let pid = pid(obj) else { return nil }
            return AudioProc(object: obj,
                             pid: pid,
                             bundleID: string(obj, kAudioProcessPropertyBundleID) ?? "",
                             input: (u32(obj, kAudioProcessPropertyIsRunningInput) ?? 0) != 0,
                             output: (u32(obj, kAudioProcessPropertyIsRunningOutput) ?? 0) != 0)
        }
    }

    static func processObject(pid: pid_t) -> AudioObjectID? {
        var a = addr(kAudioHardwarePropertyTranslatePIDToProcessObject)
        var p = pid
        var obj = AudioObjectID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioObjectID>.size)
        let st = AudioObjectGetPropertyData(system, &a, UInt32(MemoryLayout<pid_t>.size), &p, &size, &obj)
        return (st == noErr && obj != kAudioObjectUnknown) ? obj : nil
    }

    static func defaultOutputDevice() -> AudioDeviceID? {
        var a = addr(kAudioHardwarePropertyDefaultOutputDevice)
        var dev = AudioDeviceID(kAudioObjectUnknown)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let st = AudioObjectGetPropertyData(system, &a, 0, nil, &size, &dev)
        return (st == noErr && dev != kAudioObjectUnknown) ? dev : nil
    }

    static func deviceUID(_ dev: AudioDeviceID) -> String? {
        string(dev, kAudioDevicePropertyDeviceUID)
    }
}

extension CA {
    /// Read only. Some USB devices expose neither control, so also inspect the actual samples.
    static var inputOff: Bool {
        guard let device = u32(system, kAudioHardwarePropertyDefaultInputDevice), device != kAudioObjectUnknown else { return true }
        var size: UInt32 = 4
        var mute: UInt32 = 0
        var a = addr(kAudioDevicePropertyMute, kAudioObjectPropertyScopeInput)
        if AudioObjectGetPropertyData(device, &a, 0, nil, &size, &mute) == noErr, mute != 0 { return true }
        a = addr(kAudioDevicePropertyVolumeScalar, kAudioObjectPropertyScopeInput)
        var gain: Float32 = 1
        size = 4
        return AudioObjectGetPropertyData(device, &a, 0, nil, &size, &gain) == noErr && gain == 0
    }
}
