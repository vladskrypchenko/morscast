import Foundation

protocol DictationRecognizer {
    func transcribe(_ samples: [Float], language: String?) throws -> String
}

extension QwenRecognizer: DictationRecognizer {}
extension ParakeetRecognizer: DictationRecognizer {
    func transcribe(_ samples: [Float], language: String?) throws -> String {
        try transcribe(samples)
    }
}

@main
enum DictationHelper {
    static func main() {
        let input = FileHandle.standardInput
        let output = FileHandle.standardOutput
        guard fcntl(output.fileDescriptor, F_SETNOSIGPIPE, 1) == 0 else { exit(1) }
        var recognizer: (any DictationRecognizer)?
        var loaded: DictationModel?
        func load(_ request: DictationWire.Request) -> (any DictationRecognizer)? {
            guard loaded != request.model else { return recognizer }
            recognizer = nil
            loaded = nil
            recognizer = try? autoreleasepool { () throws -> any DictationRecognizer in
                switch request.model.family {
                case .qwen: try QwenRecognizer(directory: request.directory)
                case .parakeet: try ParakeetRecognizer(directory: request.directory, model: request.model)
                case .tinyASR: try TinyASRRecognizer(directory: request.directory)
                }
            }
            if recognizer != nil { loaded = request.model }
            return recognizer
        }
        func respond(_ request: DictationWire.Request, _ status: DictationWire.Response.Status) throws {
            try DictationWire.write(DictationWire.Response(id: request.id, status: status), to: output)
        }
        do {
            while let request = try DictationWire.read(DictationWire.Request.self, from: input) {
                try DictationTensor.checkParent()
                let carriesAudio = request.kind == .transcribe || request.kind == .push
                guard (carriesAudio ? 1...DictationWire.maximumSamples : 0...0).contains(request.sampleCount),
                    request.directory.isFileURL
                else {
                    throw DictationInferenceError.invalidAudio
                }
                switch request.kind {
                case .transcribe:
                    guard let recognizer = load(request) else { try respond(request, .failed); continue }
                    try respond(request, .ready)
                    try autoreleasepool {
                        let samples = try readSamples(request.sampleCount, from: input)
                        do {
                            let text = try recognizer.transcribe(samples, language: request.language)
                            try DictationWire.write(
                                DictationWire.Response(id: request.id, status: .result, text: text), to: output)
                        } catch {
                            try respond(request, .failed)
                        }
                    }
                case .open:
                    guard let live = load(request) as? TinyASRRecognizer,
                        (try? live.open(language: request.language)) != nil
                    else { try respond(request, .failed); continue }
                    try respond(request, .ready)
                case .push, .finish:
                    // Audio always follows a push header, so it is read even when the session is gone.
                    let samples = try carriesAudio ? readSamples(request.sampleCount, from: input) : []
                    let live = loaded == request.model ? recognizer as? TinyASRRecognizer : nil
                    guard let live,
                        let update = try? (request.kind == .push ? live.push(samples) : live.finish())
                    else { try respond(request, .failed); continue }
                    try DictationWire.write(
                        DictationWire.Response(
                            id: request.id, status: request.kind == .push ? .update : .result,
                            text: update.committed, tentative: update.tentative),
                        to: output)
                }
            }
        } catch {
            exit(1)
        }
    }

    private static func readSamples(_ count: Int, from input: FileHandle) throws -> [Float] {
        let data = try DictationWire.readExactly(count * MemoryLayout<Float>.size, from: input)
        let samples = [Float](unsafeUninitializedCapacity: count) { buffer, initialized in
            data.withUnsafeBytes { bytes in
                UnsafeMutableRawBufferPointer(buffer).copyMemory(from: bytes)
            }
            initialized = count
        }
        guard samples.allSatisfy({ $0.isFinite }) else { throw DictationInferenceError.invalidAudio }
        return samples
    }
}
