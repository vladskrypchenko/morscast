import Foundation

/// A recognizer fed while the user speaks; Soniox in the cloud and TinyASR on this Mac share it.
@MainActor
protocol DictationStream: AnyObject {
    /// Takes the whole recording so far; only the part not yet sent goes on.
    func send(_ samples: [Float])
    /// Ends the audio and returns the finalized text not yet handed to `onWords`.
    func finish(with samples: [Float]) async throws -> String
    func cancel()
}

extension SonioxStream: DictationStream {}

/// One TinyASR session in the dictation helper for a whole recording. Audio is pushed as it is
/// captured, one step at a time; each step's committed sentences go to `onWords`, and they and the
/// open sentence's guess go to `onPreview` for display.
@MainActor
final class TinyASRStream: DictationStream {
    private let models: DictationModelStore
    private let onWords: (String) -> Void
    private let onPreview: (_ final: String, _ tentative: String) -> Void
    private let onFailure: (Error) -> Void
    private var opening: Task<UUID?, Never>?
    private var pump: Task<Void, Never>?
    private var latest: [Float] = []
    private var sentSamples = 0
    private var hasCommitted = false
    private var finishing = false
    private var pending = ""
    private var failure: Error?
    private var session: UUID?
    private var isOver = false

    init(
        models: DictationModelStore, model: DictationModel, language: String?,
        onWords: @escaping (String) -> Void,
        onPreview: @escaping (_ final: String, _ tentative: String) -> Void,
        onFailure: @escaping (Error) -> Void
    ) {
        self.models = models
        self.onWords = onWords
        self.onPreview = onPreview
        self.onFailure = onFailure
        opening = Task { [weak self] in
            do {
                let session = try await models.beginStream(model: model, language: language)
                guard let self, !isOver else {
                    models.cancelStream(session)
                    return nil
                }
                self.session = session
                return session
            } catch {
                self?.fail(error)
                return nil
            }
        }
    }

    func send(_ samples: [Float]) {
        guard !isOver, failure == nil, samples.count > latest.count else { return }
        latest = samples
        guard pump == nil else { return }
        pump = Task { [weak self] in
            await self?.drain()
            self?.pump = nil
        }
    }

    func finish(with samples: [Float]) async throws -> String {
        finishing = true
        send(samples)
        await withTaskCancellationHandler {
            await pump?.value
            await drain()
        } onCancel: {
            Task { @MainActor [weak self] in self?.cancel() }
        }
        try Task.checkCancellation()
        if let failure { throw failure }
        guard let session, !isOver else { throw CancellationError() }
        let rest = try await models.finishStream(session)
        isOver = true
        try Task.checkCancellation()
        return pending + spaced(rest)
    }

    func cancel() {
        guard !isOver else { return }
        isOver = true
        opening?.cancel()
        pump?.cancel()
        if let session { models.cancelStream(session) }
    }

    /// Steps run one at a time, each taking all audio heard since the last, so a slow step never queues.
    private func drain() async {
        guard let session = await opening?.value else { return }
        while !isOver, failure == nil, sentSamples < latest.count {
            let fresh = Array(latest[sentSamples...])
            sentSamples = latest.count
            do {
                apply(try await models.pushStream(session, samples: fresh))
            } catch {
                fail(error)
            }
        }
    }

    private func apply(_ update: DictationStreamUpdate) {
        guard !isOver else { return }
        guard !update.committed.isEmpty || update.tentative != nil else { return }
        let words = spaced(update.committed)
        let tentative = update.tentative ?? ""
        onPreview(words, hasCommitted && !tentative.isEmpty ? " " + tentative : tentative)
        guard !words.isEmpty else { return }
        if finishing { pending += words } else { onWords(words) }
    }

    /// Sentences arrive bare, so every one after the first gets the space that separates it.
    private func spaced(_ text: String) -> String {
        guard !text.isEmpty else { return "" }
        defer { hasCommitted = true }
        return hasCommitted ? " " + text : text
    }

    private func fail(_ error: Error) {
        guard !isOver, failure == nil else { return }
        failure = error
        if !finishing { onFailure(error) }
    }
}
