import CTinyASR
import Darwin
import Foundation

/// tinyasr on the CPU: a whole recording in one full-context pass, or a live session fed as it is heard.
final class TinyASRRecognizer: DictationRecognizer {
    private let models: OpaquePointer
    private let languages: Set<String>
    private var session: OpaquePointer?
    /// The panel shows only the end of a long guess, and a response must stay under the message cap.
    private static let tentativeLimit = 2_000

    init(directory: URL) throws {
        let recognizer = try Data(contentsOf: directory.appending(path: "model.tzf"))
        let detector = try Data(contentsOf: directory.appending(path: "silero_vad.onnx"))
        var reason = [CChar](repeating: 0, count: 256)
        let count = reason.count
        let loaded = recognizer.withUnsafeBytes { asr in
            detector.withUnsafeBytes { vad in
                tinyasr_load(
                    asr.bindMemory(to: UInt8.self).baseAddress, asr.count,
                    vad.bindMemory(to: UInt8.self).baseAddress, vad.count, &reason, count)
            }
        }
        guard let loaded else { throw DictationInferenceError.incompatibleModel }
        tinyasr_set_threads(loaded, Self.threads)
        languages = Set(
            (0..<tinyasr_lang_count(loaded)).compactMap { index in
                tinyasr_lang(loaded, index).map { String(cString: $0) }
            })
        models = loaded
    }

    deinit {
        if let session { tinyasr_session_free(session) }
        tinyasr_free(models)
    }

    func transcribe(_ samples: [Float], language: String?) throws -> String {
        guard !samples.isEmpty, samples.count <= DictationWire.maximumSamples else {
            throw DictationInferenceError.invalidAudio
        }
        let file = samples.withUnsafeBufferPointer {
            tinyasr_file_new(models, $0.baseAddress, $0.count, hint(language), 0)
        }
        guard let file else { throw DictationInferenceError.incompatibleModel }
        defer { tinyasr_file_free(file) }
        var text = ""
        while let piece = tinyasr_file_next(file) {
            try DictationTensor.checkParent()
            let words = try DictationStreamUpdate.fileText(Data(bytes: piece, count: strlen(piece)))
            text = DictationStreamUpdate.joined(text, words)
        }
        return text
    }

    func open(language: String?) throws {
        close()
        guard let created = tinyasr_session_new(models, hint(language), nil, nil, 0, 0) else {
            throw DictationInferenceError.incompatibleModel
        }
        session = created
    }

    func push(_ samples: [Float]) throws -> DictationStreamUpdate {
        guard let session else { throw DictationInferenceError.incompatibleModel }
        let events = samples.withUnsafeBufferPointer {
            tinyasr_session_push(session, $0.baseAddress, $0.count)
        }
        return try update(from: events)
    }

    func finish() throws -> DictationStreamUpdate {
        guard let session else { throw DictationInferenceError.incompatibleModel }
        defer { close() }
        return try update(from: tinyasr_session_finish(session))
    }

    private func close() {
        if let session { tinyasr_session_free(session) }
        session = nil
    }

    private func update(from events: UnsafePointer<CChar>?) throws -> DictationStreamUpdate {
        guard let events else { throw DictationInferenceError.incompatibleModel }
        var update = try DictationStreamUpdate.parse(Data(bytes: events, count: strlen(events)))
        if let guess = update.tentative, guess.count > Self.tentativeLimit {
            update.tentative = String(guess.suffix(Self.tentativeLimit))
        }
        return update
    }

    /// A code the model file does not name would be ignored, so it falls back to all its languages.
    private func hint(_ language: String?) -> String? {
        language.flatMap { languages.contains($0) ? $0 : nil }
    }

    /// tinyasr's guidance: the performance cores, since a step waits for its slowest thread.
    private static var threads: UInt32 {
        var cores: Int32 = 0
        var size = MemoryLayout<Int32>.size
        let found = sysctlbyname("hw.perflevel0.physicalcpu", &cores, &size, nil, 0) == 0 && cores > 0
        return UInt32(min(4, found ? Int(cores) : ProcessInfo.processInfo.activeProcessorCount))
    }
}
