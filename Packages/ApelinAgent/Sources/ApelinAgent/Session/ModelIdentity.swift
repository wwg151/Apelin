import Foundation

/// Relay namespaces may prefix a model ID (`cn:foo`, `vendor/foo`), but
/// hyphens and version suffixes inside an ID distinguish actual models.
enum ModelIdentity {
    static let minimumLength = 6
    private static let breaks: Set<Character> = [":", "/", "-", ".", "@", "_", " ", ","]

    /// The complete ID and the remaining ID after each relay namespace.
    static func candidates(_ id: String) -> [String] {
        var candidates: [String] = []
        var tail = id[...]
        while true {
            let candidate = tail.trimmingCharacters(in: .whitespacesAndNewlines)
            if candidate.count >= minimumLength { candidates.append(candidate) }
            guard let split = tail.firstIndex(where: { $0 == ":" || $0 == "/" }) else { break }
            tail = tail[tail.index(after: split)...]
        }
        return candidates
    }

    /// A name with every break written the same way, so a catalog's own
    /// spelling of a model and a relay's are one name: `deepseek-v4.1-flash`,
    /// `deepseek_v4.1_flash` and `DeepSeek V4.1 Flash` all become
    /// `deepseek v4.1 flash`. A name spelled with none of the breaks is kept
    /// as it is.
    static func normalized(_ name: String) -> String {
        var words: [String] = []
        var word = ""
        for character in name.lowercased() {
            if breaks.contains(character) {
                if !word.isEmpty {
                    words.append(word)
                    word = ""
                }
            } else {
                word.append(character)
            }
        }
        if !word.isEmpty { words.append(word) }
        return words.joined(separator: " ")
    }
}
