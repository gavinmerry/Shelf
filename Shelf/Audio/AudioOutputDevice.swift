import AVFoundation
import CoreAudio
import Foundation

struct AudioOutputDevice: Identifiable, Hashable, Sendable {
    /// The CoreAudio device UID, which survives reboots and reconnects. Persist this, not `deviceID`.
    var id: String
    var name: String
    /// Valid only for the current boot of coreaudiod.
    var deviceID: AudioDeviceID
    var outputChannelCount: Int
}

/// What the user picked in Settings (DESIGN.md §7).
enum AudioOutputSelection: Hashable, Sendable {
    case systemDefault
    case device(uid: String)

    var uid: String? {
        if case let .device(uid) = self { return uid }
        return nil
    }

    /// What a stored `outputDeviceUID` means. No stored UID is "same as system", which is also what
    /// an unset preference reads as, so the two cannot drift apart (GitHub #70).
    init(storedUID: String?) {
        self = storedUID.map { AudioOutputSelection.device(uid: $0) } ?? .systemDefault
    }
}

enum AudioOutputDeviceError: Error, LocalizedError {
    case deviceNotFound(uid: String)
    case couldNotSelect(name: String, reason: String)

    var errorDescription: String? {
        switch self {
        case let .deviceNotFound(uid):
            "The chosen output device isn't connected (\(uid))."
        case let .couldNotSelect(name, reason):
            "Couldn't switch output to \(name): \(reason)"
        }
    }
}

enum AudioOutputDevices {
    static func available() -> [AudioOutputDevice] {
        deviceIDs().compactMap { describe($0) }.sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }
    }

    static func systemDefaultDeviceID() -> AudioDeviceID? {
        var address = globalAddress(kAudioHardwarePropertyDefaultOutputDevice)
        var deviceID = AudioDeviceID(0)
        var size = UInt32(MemoryLayout<AudioDeviceID>.size)
        let status = AudioObjectGetPropertyData(
            AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &deviceID
        )
        guard status == noErr, deviceID != kAudioObjectUnknown else { return nil }
        return deviceID
    }

    static func systemDefault() -> AudioOutputDevice? {
        systemDefaultDeviceID().flatMap { describe($0) }
    }

    static func deviceID(forUID uid: String) -> AudioDeviceID? {
        deviceIDs().first { stringProperty(kAudioDevicePropertyDeviceUID, of: $0) == uid }
    }

    /// Resolves a selection to a concrete device ID, or nil for "follow the system default".
    static func resolve(_ selection: AudioOutputSelection) throws -> AudioDeviceID? {
        switch selection {
        case .systemDefault:
            return nil
        case let .device(uid):
            guard let id = deviceID(forUID: uid) else {
                throw AudioOutputDeviceError.deviceNotFound(uid: uid)
            }
            return id
        }
    }

    // MARK: - CoreAudio plumbing

    private static func globalAddress(_ selector: AudioObjectPropertySelector) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
    }

    private static func deviceIDs() -> [AudioDeviceID] {
        var address = globalAddress(kAudioHardwarePropertyDevices)
        var size: UInt32 = 0
        guard
            AudioObjectGetPropertyDataSize(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size) == noErr,
            size > 0
        else { return [] }
        var ids = [AudioDeviceID](repeating: 0, count: Int(size) / MemoryLayout<AudioDeviceID>.size)
        guard
            AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &ids) == noErr
        else { return [] }
        return ids
    }

    private static func describe(_ id: AudioDeviceID) -> AudioOutputDevice? {
        let channels = outputChannelCount(of: id)
        guard channels > 0 else { return nil }
        let uid = stringProperty(kAudioDevicePropertyDeviceUID, of: id)
        guard !uid.isEmpty else { return nil }
        let name = stringProperty(kAudioObjectPropertyName, of: id)
        return AudioOutputDevice(
            id: uid,
            name: name.isEmpty ? uid : name,
            deviceID: id,
            outputChannelCount: channels
        )
    }

    private static func outputChannelCount(of id: AudioDeviceID) -> Int {
        var address = AudioObjectPropertyAddress(
            mSelector: kAudioDevicePropertyStreamConfiguration,
            mScope: kAudioDevicePropertyScopeOutput,
            mElement: kAudioObjectPropertyElementMain
        )
        var size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size > 0 else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(
            byteCount: Int(size),
            alignment: MemoryLayout<AudioBufferList>.alignment
        )
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        let list = UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self))
        return list.reduce(0) { $0 + Int($1.mNumberChannels) }
    }

    private static func stringProperty(_ selector: AudioObjectPropertySelector, of id: AudioDeviceID) -> String {
        var address = globalAddress(selector)
        var size = UInt32(MemoryLayout<CFString?>.size)
        var value: CFString?
        let status = withUnsafeMutablePointer(to: &value) {
            AudioObjectGetPropertyData(id, &address, 0, nil, &size, $0)
        }
        guard status == noErr else { return "" }
        return value as String? ?? ""
    }
}

/// Holds the CoreAudio listener blocks so they can be removed from a nonisolated `deinit`.
/// Only ever touched from the main actor; `@unchecked` because `AudioObjectPropertyListenerBlock`
/// carries no Sendable annotation.
private final class AudioOutputListenerRegistry: @unchecked Sendable {
    private var entries: [(AudioObjectPropertyAddress, AudioObjectPropertyListenerBlock)] = []

    func add(_ address: AudioObjectPropertyAddress, _ block: @escaping AudioObjectPropertyListenerBlock) {
        entries.append((address, block))
    }

    deinit {
        for (address, block) in entries {
            var mutable = address
            AudioObjectRemovePropertyListenerBlock(
                AudioObjectID(kAudioObjectSystemObject), &mutable, DispatchQueue.main, block
            )
        }
    }
}

/// Fires when devices are plugged in or removed, or the system default output changes.
/// The handler runs on the main actor.
@MainActor
final class AudioOutputDeviceWatcher {
    private let onChange: @MainActor () -> Void
    private let registry = AudioOutputListenerRegistry()

    init(onChange: @escaping @MainActor () -> Void) {
        self.onChange = onChange
        observe(kAudioHardwarePropertyDevices)
        observe(kAudioHardwarePropertyDefaultOutputDevice)
    }

    private func observe(_ selector: AudioObjectPropertySelector) {
        var address = AudioObjectPropertyAddress(
            mSelector: selector,
            mScope: kAudioObjectPropertyScopeGlobal,
            mElement: kAudioObjectPropertyElementMain
        )
        let handler = onChange
        let block: AudioObjectPropertyListenerBlock = { _, _ in
            MainActor.assumeIsolated { handler() }
        }
        guard AudioObjectAddPropertyListenerBlock(
            AudioObjectID(kAudioObjectSystemObject), &address, DispatchQueue.main, block
        ) == noErr else { return }
        registry.add(address, block)
    }
}
