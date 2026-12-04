import Foundation

enum DictationModel: String, CaseIterable, Identifiable, Codable, Sendable {
    struct ParakeetConfiguration: Sendable {
        let joint: String
        let blankToken: Int
        let encoderUsesGPU: Bool
    }
    enum Family: String, CaseIterable, Identifiable {
        case parakeet = "Parakeet", qwen = "Qwen", tinyASR = "TinyASR"
        var id: Self { self }
    }
    /// A gzip file of the pinned tinyasr revision, unpacked to `file` once its checksum matches.
    struct Archive: Sendable {
        let source: String
        let file: String
        let size: Int64
        let sha256: String
        var packedName: String { String(source.split(separator: "/").last ?? "") }
    }
    case redux
    case ultra
    case qwenSmall = "qwen-0.6b"
    case qwenLarge = "qwen-1.7b"
    case tinyEnRuUk = "tinyasr-en-ru-uk"
    case tinyEnEsItPt = "tinyasr-en-es-it-pt"
    case tinyFrDe = "tinyasr-fr-de"
    case tinyPlCsSk = "tinyasr-pl-cs-sk"
    case tinyTrAz = "tinyasr-tr-az"
    case tinyAr = "tinyasr-ar"
    case tinyZh = "tinyasr-zh"
    case tinyHiMrUr = "tinyasr-hi-mr-ur"
    case tinyIdMs = "tinyasr-id-ms"
    case tinyEnFa = "tinyasr-en-fa"
    case tinyEnKm = "tinyasr-en-km"
    case tinyUz = "tinyasr-uz"

    static let tinyASRRevision = "074a32767c4e9a1088355399156372b38ee09354"
    private static let tinyASRPrefix = "tinyasr-"

    var id: Self { self }
    var title: String { "\(family.rawValue) · \(variantTitle)" }
    var variantTitle: String {
        switch self {
        case .ultra: "Ultra"
        case .redux: "Redux"
        case .qwenSmall: "0.6B"
        case .qwenLarge: "1.7B"
        default: languageTitle
        }
    }

    var summary: String {
        switch self {
        case .redux: String(localized: "Lightweight and efficient.")
        case .ultra: String(localized: "Higher accuracy, larger download.")
        case .qwenSmall: String(localized: "Smaller and faster.")
        case .qwenLarge: String(localized: "Higher accuracy, more memory.")
        default: String(localized: "Types words as you speak.")
        }
    }

    var family: Family {
        switch self {
        case .ultra, .redux: .parakeet
        case .qwenSmall, .qwenLarge: .qwen
        default: .tinyASR
        }
    }
    var isQwen: Bool { family == .qwen }
    /// Recognizes while the user speaks, so words reach the panel and the caret before the press ends.
    var streams: Bool { family == .tinyASR }
    var parakeetConfiguration: ParakeetConfiguration? {
        switch self {
        case .ultra, .redux:
            .init(joint: "JointDecisionv3", blankToken: 8192, encoderUsesGPU: self == .redux)
        default: nil
        }
    }
    var coverage: String {
        switch family {
        case .parakeet: String(localized: "25 languages")
        case .qwen: String(localized: "30 languages and 22 Chinese dialects")
        case .tinyASR: String(localized: "Small download, private")
        }
    }
    var folderName: String { family == .parakeet ? "parakeet-\(rawValue)" : rawValue }
    var approximateInstalledMegabytes: Int {
        switch self {
        case .ultra: 632
        case .redux: 220
        case .qwenSmall: 940
        case .qwenLarge: 2352
        default: (pack?.installedMegabytes ?? 0) + 2
        }
    }

    var components: Set<String> {
        switch family {
        case .qwen: return ["encoder.mlmodelc", "decoder.mlmodelc", "embedding.mlmodelc", "config.json"]
        case .tinyASR: return Set(archives.map(\.file))
        case .parakeet:
            guard let configuration = parakeetConfiguration else { return [] }
            return [
                "Preprocessor.mlmodelc", "Encoder.mlmodelc", "Decoder.mlmodelc",
                configuration.joint + ".mlmodelc", "parakeet_vocab.json"
            ]
        }
    }

    var requiredFiles: Set<String> { components.union(isQwen ? ["vocab.json", "merges.txt"] : []) }

    var repository: String {
        switch self {
        case .ultra, .redux: "FluidInference/\(folderName)-coreml"
        case .qwenSmall: "UniMocha/Qwen3-ASR-0.6B-CoreML-INT8"
        case .qwenLarge: "UniMocha/Qwen3-ASR-1.7B-CoreML-INT8"
        default: "dkaraush/tinyasr"
        }
    }

    var revision: String {
        switch self {
        case .ultra: "95eaa59a39d4394f047a4dc5cce480388a60d1b6"
        case .redux: "8c5ef97a29cd120dc76b354b3f22b7fec3b486f9"
        case .qwenSmall: "27b7a26835d7c2cd1cf774b4c490eb5519ca71a0"
        case .qwenLarge: "06312fbac1383cd22e1000c28b017634e03251a2"
        default: Self.tinyASRRevision
        }
    }

    /// The codes a TinyASR model file names, in its order; the recognizer's language hint is one of them.
    var languageCodes: [String] { pack?.languages ?? [] }

    var archives: [Archive] {
        guard let pack else { return [] }
        return [
            Archive(
                source: "models/\(pack.name).tzf.gz", file: "model.tzf", size: pack.size, sha256: pack.sha256),
            Archive(
                source: "models/silero_vad.onnx.gz", file: "silero_vad.onnx", size: 1_936_861,
                sha256: "4f4fd094f7d05a852d037c5c190c91fd2c0b87047f4f788da63ad7322e7fbc13")
        ]
    }

    static func isStreamingLanguage(_ code: String) -> Bool {
        allCases.contains { $0.languageCodes.contains(code) }
    }

    /// A pack code's name for the language picker; nil for dialect tags `Locale` cannot name.
    static func languageName(_ code: String, locale: Locale) -> String? {
        locale.localizedString(forIdentifier: code)
    }

    private var languageTitle: String {
        var seen = Set<String>()
        let names = languageCodes.compactMap { code -> String? in
            let base = String(code.prefix { $0 != "-" })
            guard seen.insert(base).inserted else { return nil }
            return Locale.current.localizedString(forLanguageCode: base) ?? base
        }
        return names.formatted(.list(type: .and, width: .narrow))
    }

    private struct Pack {
        let name: String
        let languages: [String]
        let size: Int64
        let sha256: String
        let installedMegabytes: Int
    }

    private var pack: Pack? {
        guard rawValue.hasPrefix(Self.tinyASRPrefix) else { return nil }
        let name = String(rawValue.dropFirst(Self.tinyASRPrefix.count))
        return switch self {
        case .tinyEnRuUk:
            Pack(
                name: name, languages: ["en", "ru", "uk"], size: 33_400_935,
                sha256: "5215d4e6c90b9c119f1267862d83833ba5b6ea9c28c5df4ebefe4265e26f2f53",
                installedMegabytes: 38)
        case .tinyEnEsItPt:
            Pack(
                name: name, languages: ["en", "es", "it", "pt"], size: 32_201_841,
                sha256: "7f2dcfcf16abd076769291aff538afa48ae08697c1ec69b90c7b9896f28b2e20",
                installedMegabytes: 37)
        case .tinyFrDe:
            Pack(
                name: name, languages: ["fr", "de"], size: 32_274_593,
                sha256: "bad824503ae2250abab9004e36e863746e540209e01200a2294314e185a6b226",
                installedMegabytes: 37)
        case .tinyPlCsSk:
            Pack(
                name: name, languages: ["pl", "cs", "sk"], size: 31_813_790,
                sha256: "571550b959e5214de3d8426db75cf108eda63bb532795200c32f0838fbb91849",
                installedMegabytes: 40)
        case .tinyTrAz:
            Pack(
                name: name, languages: ["tr", "az"], size: 31_313_514,
                sha256: "84120b4649fa4d0d44888ef149d03cac9e4cdfd895d3dd17739f07cc63c85f67",
                installedMegabytes: 37)
        case .tinyAr:
            Pack(
                name: name,
                languages: [
                    "ar", "ar-EG", "ar-Levantine", "ar-Gulf", "ar-IQ", "ar-MA", "ar-DZ", "ar-TN", "ar-LY",
                    "ar-SD", "ar-YE", "ar-MR"
                ],
                size: 31_288_207,
                sha256: "5fe1ead077de58c3ad899b9ca8f25bf64797872ca8f8a380d41a8ed927e8cbb4",
                installedMegabytes: 48)
        case .tinyZh:
            Pack(
                name: name, languages: ["zh-Hans", "zh-Hant"], size: 37_248_441,
                sha256: "5c381dab6ed388ac485c957835e3fe0d67edaebf00c98163b0666dabab478eea",
                installedMegabytes: 50)
        case .tinyHiMrUr:
            Pack(
                name: name, languages: ["hi", "hi-Deva", "mr", "mr-Deva", "ur"], size: 31_845_599,
                sha256: "5f537351717b1770462a9d5b5c073e02a8f861b7610afcf517f7b7127cff3840",
                installedMegabytes: 43)
        case .tinyIdMs:
            Pack(
                name: name, languages: ["id", "ms"], size: 31_307_751,
                sha256: "6182c427226c7ac59e92690fb86cde8414eba8ecb41af1d048bfb19d0e552756",
                installedMegabytes: 37)
        case .tinyEnFa:
            Pack(
                name: name, languages: ["en", "fa"], size: 30_111_631,
                sha256: "026ec5da9f9eede7619f2c18e1fe2766a389dd6368f998572d2edc7cb9e36411",
                installedMegabytes: 35)
        case .tinyEnKm:
            Pack(
                name: name, languages: ["en", "km"], size: 30_127_841,
                sha256: "3c967ecf85208ef859f8610084df306b844f01a82f072aeda1413f960774d590",
                installedMegabytes: 35)
        case .tinyUz:
            Pack(
                name: name, languages: ["en", "uz-Latn", "uz-Latin-Russian", "uz-Cyrl"], size: 34_192_850,
                sha256: "525696fb30a35ca5adb5615faec55553f451b9c2aa5401b33fa15bec2ae833b6",
                installedMegabytes: 39)
        case .redux, .ultra, .qwenSmall, .qwenLarge: nil
        }
    }
}
