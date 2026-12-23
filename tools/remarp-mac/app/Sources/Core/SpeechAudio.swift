import Foundation

/// Turns what Core Audio delivers into what speech recognition takes: 16-bit little-endian mono at
/// 16 kHz, in pieces of a tenth of a second.
struct SpeechMixer {
    static let rate = 16_000.0, chunk = 1_600

    static func seconds(_ sound: Data) -> Double { Double(sound.count / 2) / rate }
    /// Whether more than a tenth of it is as loud as speech.
    static func isLoud(_ sound: Data) -> Bool {
        let samples = sound.count / 2
        let loud = sound.withUnsafeBytes { bytes in
            (0..<samples).reduce(0) { $0 + (abs(Int(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: $1 * 2, as: Int16.self)))) > 800 ? 1 : 0) }
        }
        return loud * 10 > samples
    }

    /// One buffer of interleaved samples.
    struct Buffer { var channels: Int, samples: UnsafeBufferPointer<Float> }

    /// Channels come in the order of the devices: some to skip, the microphone, then the system.
    private let skip: Int, microphone: Int
    /// Input samples in one output sample, how much of that is still to come, and its sum so far.
    private let step: Double
    private var missing: Double, sum = 0.0
    private var ready: [Int16] = []

    init(skip: Int, microphone: Int, rate: Double) {
        self.skip = skip
        self.microphone = microphone
        step = max(rate, 1) / Self.rate
        missing = step
        ready.reserveCapacity(Self.chunk)
    }

    /// The pieces that became complete.
    mutating func add(_ buffers: [Buffer]) -> [Data] {
        let usable = buffers.filter { $0.channels > 0 && !$0.samples.isEmpty }
        guard let frames = usable.map({ $0.samples.count / $0.channels }).min() else { return [] }
        var pieces: [Data] = []
        for frame in 0..<frames {
            // Each source is averaged over its channels, so a stereo source is not twice as loud.
            var voice = 0.0, system = 0.0, voices = 0.0, systems = 0.0, channel = 0
            for buffer in buffers {
                let filled = buffer.channels > 0 && !buffer.samples.isEmpty
                for i in 0..<buffer.channels {
                    let value = filled ? Double(buffer.samples[frame * buffer.channels + i]) : 0
                    if channel >= skip + microphone { system += value; systems += 1 }
                    else if channel >= skip { voice += value; voices += 1 }
                    channel += 1
                }
            }
            take((voices > 0 ? voice / voices : 0) + (systems > 0 ? system / systems : 0), &pieces)
        }
        return pieces
    }

    /// Averages the input over each output sample. That also keeps most of the sound above what
    /// 16 kHz can carry from folding back into speech.
    private mutating func take(_ value: Double, _ pieces: inout [Data]) {
        var left = 1.0
        while left > 1e-9 {
            let part = min(left, missing)
            sum += value * part
            missing -= part
            left -= part
            guard missing <= 1e-9 else { continue }
            let level = sum / step
            ready.append(Int16((min(max(level.isFinite ? level : 0, -1), 1) * 32_767).rounded()))
            sum = 0
            missing = step
            guard ready.count == Self.chunk else { continue }
            pieces.append(ready.map(\.littleEndian).withUnsafeBytes { Data($0) })
            ready.removeAll(keepingCapacity: true)
        }
    }
}

/// Finds the pauses between sentences in the pieces of sound, where one recognizer can hand over to
/// another without cutting a word.
struct SpeechPauses {
    /// This many quiet pieces in a row (tenths of a second) are a pause.
    static let length = 4
    /// The level of the room: it falls at once and rises slowly, so speech does not become the norm.
    private var room = 3_000.0
    private var quiet = 0

    /// Whether a pause lasts at the end of this piece.
    mutating func add(_ piece: Data) -> Bool {
        let samples = piece.count / 2
        guard samples > 0 else { return quiet >= Self.length }
        let power = piece.withUnsafeBytes { bytes in
            (0..<samples).reduce(0.0) { sum, index in
                let value = Double(Int16(littleEndian: bytes.loadUnaligned(fromByteOffset: index * 2, as: Int16.self)))
                return sum + value * value
            }
        }
        let level = (power / Double(samples)).squareRoot()
        room = min(level, room * 1.01 + 0.1)
        quiet = level <= max(room * 2.5, 60) ? quiet + 1 : 0
        return quiet >= Self.length
    }
}

/// Opens and closes one capture, one after the other on its own queue. `open` reaches the queue
/// from another thread, so a `close` right after it can come first: then the capture stays closed.
final class CaptureGate: @unchecked Sendable {
    let queue: DispatchQueue
    private var closed = false

    init(_ label: String) { queue = DispatchQueue(label: label) }

    func open(_ work: @escaping () throws -> Void) async throws {
        try await withCheckedThrowingContinuation { (done: CheckedContinuation<Void, Error>) in
            queue.async { done.resume(with: Result { if !self.closed { try work() } }) }
        }
    }
    func close(_ work: @escaping () -> Void) {
        queue.async {
            self.closed = true
            work()
        }
    }
}
