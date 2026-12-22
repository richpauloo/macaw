import AVFoundation

/// Where the live transcriber reads audio from: the microphone, or (for
/// `macaw transcribe --live`) a file played back in real time.
protocol AudioSource: AnyObject {
    /// Samples recorded so far.
    var count: Int { get }
    /// A copy of the samples from `start` on (16 kHz mono).
    func samples(from start: Int) -> [Float]
}

/// The microphone, converted to 16 kHz mono Float. Audio stays in memory for one
/// dictation and is dropped after it.
final class Recorder: AudioSource {
    enum Failure: Error, CustomStringConvertible {
        case noInput
        var description: String { "No microphone is available." }
    }

    private var engine = AVAudioEngine()
    private let lock = NSLock()
    private var buffer: [Float] = []
    private var lastLevel: Float = 0
    private(set) var isRecording = false
    private static let format = AVAudioFormat(commonFormat: .pcmFormatFloat32, sampleRate: 16_000,
                                              channels: 1, interleaved: false)!

    var count: Int { lock.lock(); defer { lock.unlock() }; return buffer.count }
    /// Loudness of the latest audio, 0...1 (for the meter).
    var level: Float { lock.lock(); defer { lock.unlock() }; return lastLevel }

    func samples(from start: Int) -> [Float] {
        lock.lock(); defer { lock.unlock() }
        guard start < buffer.count else { return [] }
        return Array(buffer[max(0, start)...])
    }

    func start() throws {
        clear()
        // A fresh engine each time follows the current default input device.
        engine = AVAudioEngine()
        let input = engine.inputNode
        let inFormat = input.outputFormat(forBus: 0)
        guard inFormat.sampleRate > 0, inFormat.channelCount > 0,
              let converter = AVAudioConverter(from: inFormat, to: Recorder.format) else { throw Failure.noInput }
        let ratio = Recorder.format.sampleRate / inFormat.sampleRate
        input.installTap(onBus: 0, bufferSize: 2048, format: inFormat) { [weak self] buf, _ in
            guard let self else { return }
            let capacity = AVAudioFrameCount(Double(buf.frameLength) * ratio) + 64
            guard let out = AVAudioPCMBuffer(pcmFormat: Recorder.format, frameCapacity: capacity) else { return }
            var fed = false
            var error: NSError?
            converter.convert(to: out, error: &error) { _, status in
                if fed { status.pointee = .noDataNow; return nil }
                fed = true
                status.pointee = .haveData
                return buf
            }
            guard error == nil, let ch = out.floatChannelData?[0], out.frameLength > 0 else { return }
            let n = Int(out.frameLength)
            var sum: Float = 0
            for i in 0..<n { sum += ch[i] * ch[i] }
            let rms = (sum / Float(n)).squareRoot()
            self.lock.lock()
            self.buffer.append(contentsOf: UnsafeBufferPointer(start: ch, count: n))
            self.lastLevel = min(1, rms * 8)
            self.lock.unlock()
        }
        engine.prepare()
        do {
            try engine.start()
        } catch {
            input.removeTap(onBus: 0)
            throw error
        }
        isRecording = true
    }

    func stop() {
        guard isRecording else { return }
        engine.inputNode.removeTap(onBus: 0)
        engine.stop()
        isRecording = false
        lock.lock(); lastLevel = 0; lock.unlock()
    }

    func clear() {
        lock.lock()
        buffer = []
        buffer.reserveCapacity(16_000 * 60)
        lastLevel = 0
        lock.unlock()
    }
}

/// A file, made available at the pace it was spoken (for testing live text without a microphone).
final class FilePlayback: AudioSource {
    private let all: [Float]
    private let started = Date()
    let speed: Double
    init(_ samples: [Float], speed: Double = 1) { all = samples; self.speed = speed }
    var count: Int { min(all.count, Int(Date().timeIntervalSince(started) * 16_000 * speed)) }
    var isFinished: Bool { count >= all.count }
    func samples(from start: Int) -> [Float] {
        let end = count
        guard start < end else { return [] }
        return Array(all[max(0, start)..<end])
    }
}
