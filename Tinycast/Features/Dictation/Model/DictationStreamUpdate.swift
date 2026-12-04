import Foundation

/// What one step of a live recognizer produced: words that are final now, and its guess after them.
struct DictationStreamUpdate: Codable, Sendable, Equatable {
    struct Word: Decodable, Sendable {
        let text: String
        /// A unit inside a word, such as a Chinese character, is written without a space before it.
        let join: Bool?
    }

    var committed = ""
    /// Nil when the step said nothing new about the guess, which then stays as it was.
    var tentative: String?

    /// tinyasr's event array: commits append in order, and the latest partial replaces the guess.
    static func parse(_ json: Data) throws -> DictationStreamUpdate {
        var update = DictationStreamUpdate()
        for event in try JSONDecoder().decode([Event].self, from: json) {
            switch event.type {
            case "commit":
                update.committed = joined(update.committed, text(of: event.words ?? []))
                update.tentative = ""
            case "partial":
                update.tentative = text(of: (event.open ?? []) + (event.tail ?? []))
            default: break
            }
        }
        return update
    }

    /// One piece of a recorded file: a plain array of final words.
    static func fileText(_ json: Data) throws -> String {
        text(of: try JSONDecoder().decode([Word].self, from: json))
    }

    static func text(of words: [Word]) -> String {
        words.reduce(into: "") { text, word in
            if !text.isEmpty, word.join != true { text += " " }
            text += word.text
        }
    }

    static func joined(_ first: String, _ second: String) -> String {
        first.isEmpty || second.isEmpty ? first + second : first + " " + second
    }

    private struct Event: Decodable {
        let type: String
        let words: [Word]?
        let open: [Word]?
        let tail: [Word]?
    }
}
