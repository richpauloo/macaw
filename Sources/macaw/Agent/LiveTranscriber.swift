import Foundation
import DictateCore

/// Turns a growing recording into live text, and into the final text when you stop.
///
/// The engine transcribes whole clips, so live text re-transcribes the part of the
/// recording that isn't settled yet, every `interval` seconds. Pieces before a pause
/// (see `Segmenter`) are transcribed once and settled ("stable"); only the rest is
/// redone ("tentative"). At the end only the last piece is left to transcribe.
/// Main thread only.
final class LiveTranscriber {
    /// (dictation id, stable text, tentative text)
    var onUpdate: ((Int, String, String) -> Void)?

    var segmenter = Segmenter()
    var language = "en"
    var mode = "clean"
    var interval: TimeInterval = 1.0

    private let host: EngineHost
    private var source: AudioSource?
    private var id = 0
    private var active = false
    private var settledSample = 0
    private var settled: [String] = []
    private var lastPreviewLength = 0
    private var busy = false
    private var finishing: ((Result<String, Error>) -> Void)?
    private var timer: Timer?

    init(host: EngineHost) { self.host = host }

    func begin(id: Int, source: AudioSource) {
        reset()
        self.id = id
        self.source = source
        active = true
        if interval > 0 {
            let t = Timer(timeInterval: interval, repeats: true) { [weak self] _ in self?.tick() }
            RunLoop.main.add(t, forMode: .common)
            timer = t
        }
    }

    /// The recording stopped: transcribe what's left and report the whole text.
    func finish(completion: @escaping (Result<String, Error>) -> Void) {
        timer?.invalidate()
        timer = nil
        guard active else { completion(.success("")); return }
        finishing = completion
        if !busy { continueFinishing() }
    }

    /// Forget this dictation; anything still running for it is ignored when it returns.
    func abandon(id: Int) {
        guard id == self.id else { return }
        reset()
    }

    private func reset() {
        timer?.invalidate()
        timer = nil
        active = false
        id = -1
        source = nil
        settledSample = 0
        settled = []
        lastPreviewLength = 0
        finishing = nil
        // `busy` is left alone: a running job still owns the engine; its result is dropped.
    }

    private var minNewAudio: Int { 4_000 }  // 0.25 s

    private func tick() {
        guard active, finishing == nil, !busy, host.isReady, let source else { return }
        let tail = source.samples(from: settledSample)
        if let cut = segmenter.nextCut(tail, from: 0) {
            run(Array(tail[..<cut])) { [weak self] text in
                guard let self else { return }
                self.settle(text, samples: cut)
                self.publish(tentative: "")
            }
        } else if tail.count >= 4_800 && tail.count - lastPreviewLength >= minNewAudio {
            lastPreviewLength = tail.count
            run(tail) { [weak self] text in self?.publish(tentative: text) }
        }
    }

    private func continueFinishing() {
        guard let source, finishing != nil else { return }
        let tail = source.samples(from: settledSample)
        let limit = Int(segmenter.limit * Double(segmenter.sampleRate))
        if tail.count > limit {
            let cut = segmenter.nextCut(tail, from: 0) ?? limit
            run(Array(tail[..<cut])) { [weak self] text in
                self?.settle(text, samples: cut)
                self?.continueFinishing()
            }
        } else {
            run(tail) { [weak self] text in
                guard let self, let done = self.finishing else { return }
                let all = TranscriptJoiner.join(self.settled + [text])
                self.finishing = nil
                self.active = false
                done(.success(all))
            }
        }
    }

    private func settle(_ text: String, samples: Int) {
        settled.append(text)
        settledSample += samples
        lastPreviewLength = 0
    }

    private func publish(tentative: String) {
        onUpdate?(id, TranscriptJoiner.join(settled), tentative.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    /// Run one transcription; `then` runs only if this dictation is still current.
    private func run(_ samples: [Float], then: @escaping (String) -> Void) {
        busy = true
        let myId = id
        host.transcribe(samples, language: language, mode: mode) { [weak self] result in
            guard let self else { return }
            self.busy = false
            if self.id == myId && self.active {
                switch result {
                case .success(let text):
                    then(text)
                case .failure(let error):
                    if let done = self.finishing {
                        self.finishing = nil
                        self.active = false
                        done(.failure(error))
                    }
                    // A failed live update is skipped; the next tick tries again.
                }
            }
            // A job (this dictation's live update, or an abandoned one's) held the engine
            // when you stopped: carry on with the final transcription.
            if self.finishing != nil && !self.busy { self.continueFinishing() }
        }
    }
}
