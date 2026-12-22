import AVFoundation
import CoreAudio

/// The microphone and the sound of this Mac, together, for speech recognition. Nothing is opened
/// before it is asked for, and nothing is written to disk.
@MainActor final class SpeechCapture: SpeechSource {
    private var tap: AnyObject?
    private var asked = false

    /// Both permission questions, while there is still time to answer them. macOS has no call that
    /// asks for system audio alone, so the first time a moment of sound is captured and dropped.
    func authorize() async throws {
        guard #available(macOS 14.2, *) else { throw TranslationProblem.systemTooOld }
        guard await AVCaptureDevice.requestAccess(for: .audio) else { throw TranslationProblem.microphoneDenied }
        guard !asked else { return }
        let trial = AudioTap()
        try await trial.start(onAudio: { _ in }, onFailure: {})
        try? await Task.sleep(nanoseconds: 500_000_000)
        trial.stop()
        asked = true
    }

    func start(onAudio: @escaping @MainActor (Data) -> Void, onFailure: @escaping @MainActor () -> Void) async throws {
        guard #available(macOS 14.2, *) else { throw TranslationProblem.systemTooOld }
        stop()
        let new = AudioTap()
        tap = new
        try await new.start(onAudio: { piece in DispatchQueue.main.async { MainActor.assumeIsolated { onAudio(piece) } } },
                            onFailure: { DispatchQueue.main.async { MainActor.assumeIsolated { onFailure() } } })
    }

    func stop() {
        if #available(macOS 14.2, *) { (tap as? AudioTap)?.stop() }
        tap = nil
    }
}

/// A Core Audio tap of every process and the default microphone in one private aggregate device.
/// The microphone is its clock; without one, the output device is. `control` runs every call that
/// opens or closes it, in order; `io` runs the callback.
@available(macOS 14.2, *)
private final class AudioTap: @unchecked Sendable {
    private let control = DispatchQueue(label: "studio.reactive.presenter.speech.control")
    private let io = DispatchQueue(label: "studio.reactive.presenter.speech.io", qos: .userInteractive)
    private var tap = AudioObjectID(kAudioObjectUnknown), device = AudioObjectID(kAudioObjectUnknown)
    private var callback: AudioDeviceIOProcID?
    private var onAudio: ((Data) -> Void)?, onFailure: (() -> Void)?
    private var watched: [(object: AudioObjectID, address: AudioObjectPropertyAddress, block: AudioObjectPropertyListenerBlock)] = []
    /// The devices and the rate it was opened with.
    private var opened = ""

    func start(onAudio: @escaping (Data) -> Void, onFailure: @escaping () -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            control.async {
                self.onAudio = onAudio
                self.onFailure = onFailure
                done.resume(with: Result { try self.open() })
            }
        }
    }

    func stop() {
        control.async {
            self.onAudio = nil
            self.onFailure = nil
            self.close()
        }
    }

    private func open() throws {
        guard let onAudio else { return }
        do {
            let description = CATapDescription(stereoGlobalTapButExcludeProcesses: [])
            description.name = "remarp"
            description.isPrivate = true
            description.muteBehavior = .unmuted
            try check(AudioHardwareCreateProcessTap(description, &tap))

            let output = Self.standard(kAudioHardwarePropertyDefaultOutputDevice)
            var clock = Self.standard(kAudioHardwarePropertyDefaultInputDevice), microphone = clock.map(Self.inputs) ?? 0, skip = 0
            if microphone == 0 {
                clock = output
                // A headset's own inputs come before the tap.
                skip = output.map(Self.inputs) ?? 0
            }
            guard let clock, let uid = Self.uid(clock) else { throw TranslationProblem.noAudio }
            microphone = min(microphone, 64)

            let parts: [String: Any] = [
                kAudioAggregateDeviceNameKey: "remarp",
                kAudioAggregateDeviceUIDKey: UUID().uuidString,
                kAudioAggregateDeviceIsPrivateKey: true,
                kAudioAggregateDeviceIsStackedKey: false,
                // Starting with the tap would wait until some app plays sound, microphone included.
                kAudioAggregateDeviceTapAutoStartKey: false,
                kAudioAggregateDeviceMainSubDeviceKey: uid,
                kAudioAggregateDeviceSubDeviceListKey: [[kAudioSubDeviceUIDKey: uid]],
                kAudioAggregateDeviceTapListKey: [[kAudioSubTapUIDKey: description.uuid.uuidString,
                                                   kAudioSubTapDriftCompensationKey: true]],
            ]
            try check(AudioHardwareCreateAggregateDevice(parts as CFDictionary, &device))
            let rate = Self.rate(device) ?? 48_000
            var mixer = SpeechMixer(skip: skip, microphone: microphone, rate: rate)
            try check(AudioDeviceCreateIOProcIDWithBlock(&callback, device, io) { _, input, _, _, _ in
                let list = UnsafeMutableAudioBufferListPointer(UnsafeMutablePointer(mutating: input))
                let buffers = list.map { buffer in
                    SpeechMixer.Buffer(channels: Int(buffer.mNumberChannels), samples: UnsafeBufferPointer(
                        start: buffer.mData?.assumingMemoryBound(to: Float.self),
                        count: buffer.mData == nil ? 0 : Int(buffer.mDataByteSize) / MemoryLayout<Float>.size))
                }
                for piece in mixer.add(buffers) { onAudio(piece) }
            })
            try check(AudioDeviceStart(device, callback))
            opened = signature()
            for selector in [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice] {
                watch(AudioObjectID(kAudioObjectSystemObject), selector)
            }
            watch(device, kAudioDevicePropertyNominalSampleRate)
        } catch {
            close()
            throw error
        }
    }

    /// Stops the callback before what it reads from goes away.
    private func close() {
        for var item in watched { AudioObjectRemovePropertyListenerBlock(item.object, &item.address, control, item.block) }
        watched = []
        if let callback {
            AudioDeviceStop(device, callback)
            AudioDeviceDestroyIOProcID(device, callback)
        }
        callback = nil
        if device != kAudioObjectUnknown { AudioHardwareDestroyAggregateDevice(device) }
        device = AudioObjectID(kAudioObjectUnknown)
        if tap != kAudioObjectUnknown { AudioHardwareDestroyProcessTap(tap) }
        tap = AudioObjectID(kAudioObjectUnknown)
    }

    /// Headphones connected or removed, or another rate: open again with what is there now.
    private func watch(_ object: AudioObjectID, _ selector: AudioObjectPropertySelector) {
        var address = Self.address(selector)
        let block: AudioObjectPropertyListenerBlock = { [weak self] _, _ in
            // A headset changes several things at once; wait until they have settled.
            self?.control.asyncAfter(deadline: .now() + 0.5) { self?.reopen() }
        }
        if AudioObjectAddPropertyListenerBlock(object, &address, control, block) == noErr { watched.append((object, address, block)) }
    }

    private func reopen() {
        guard onAudio != nil, device != kAudioObjectUnknown, signature() != opened else { return }
        close()
        do { try open() } catch { onFailure?() }
    }

    private func signature() -> String {
        let ends = [kAudioHardwarePropertyDefaultInputDevice, kAudioHardwarePropertyDefaultOutputDevice].map { Self.standard($0).flatMap(Self.uid) ?? "" }
        return (ends + ["\(Self.rate(device) ?? 0)"]).joined(separator: "\n")
    }

    private func check(_ status: OSStatus) throws {
        guard status == noErr else { throw TranslationProblem.noAudio }
    }

    // MARK: Properties

    private static func address(_ selector: AudioObjectPropertySelector,
                                _ scope: AudioObjectPropertyScope = kAudioObjectPropertyScopeGlobal) -> AudioObjectPropertyAddress {
        AudioObjectPropertyAddress(mSelector: selector, mScope: scope, mElement: kAudioObjectPropertyElementMain)
    }
    private static func standard(_ selector: AudioObjectPropertySelector) -> AudioObjectID? {
        var address = Self.address(selector), id = AudioObjectID(kAudioObjectUnknown), size = UInt32(MemoryLayout<AudioObjectID>.size)
        guard AudioObjectGetPropertyData(AudioObjectID(kAudioObjectSystemObject), &address, 0, nil, &size, &id) == noErr,
              id != kAudioObjectUnknown else { return nil }
        return id
    }
    private static func uid(_ id: AudioObjectID) -> String? {
        var address = Self.address(kAudioDevicePropertyDeviceUID), value: Unmanaged<CFString>?, size = UInt32(MemoryLayout<Unmanaged<CFString>?>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr else { return nil }
        return value?.takeRetainedValue() as String?
    }
    private static func rate(_ id: AudioObjectID) -> Double? {
        var address = Self.address(kAudioDevicePropertyNominalSampleRate), value = 0.0, size = UInt32(MemoryLayout<Double>.size)
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, &value) == noErr, (8_000...384_000).contains(value) else { return nil }
        return value
    }
    private static func inputs(_ id: AudioObjectID) -> Int {
        var address = Self.address(kAudioDevicePropertyStreamConfiguration, kAudioObjectPropertyScopeInput), size: UInt32 = 0
        guard AudioObjectGetPropertyDataSize(id, &address, 0, nil, &size) == noErr, size >= UInt32(MemoryLayout<AudioBufferList>.size) else { return 0 }
        let raw = UnsafeMutableRawPointer.allocate(byteCount: Int(size), alignment: MemoryLayout<AudioBufferList>.alignment)
        defer { raw.deallocate() }
        guard AudioObjectGetPropertyData(id, &address, 0, nil, &size, raw) == noErr else { return 0 }
        return UnsafeMutableAudioBufferListPointer(raw.assumingMemoryBound(to: AudioBufferList.self)).reduce(0) { $0 + Int($1.mNumberChannels) }
    }
}
