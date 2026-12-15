import Foundation

/// Only an unambiguous navigation clause may run before the end of speech.
struct SpokenCommand {
    let text: String
    let words: [String]
    static let connectors: Set<String> = ["and", "then", "e", "poi", "quindi", "dopo"]
    static let stops: Set<String> = [
        "stop", "cancel", "abort", "ferma", "fermati", "annulla", "basta", "interrompi",
    ]
    static let unfinished: Set<String> = [
        "a", "ad", "al", "alla", "allo", "alle", "ai", "agli", "che", "come", "con", "da", "dal", "dalla", "dei",
        "del", "della",
        "di", "delle", "e", "ed", "fino", "fra", "gli", "i", "il", "in", "la", "le", "lo", "ma", "nel", "nella",
        "no",
        "non", "o", "per", "poi", "prima", "quindi", "se", "su", "sul", "sulla", "tra", "un", "una", "uno",
        "anzi",
        "apri", "scorri", "cerca", "cercami", "scrivi", "digita", "clicca", "trova", "mostrami", "vai", "metti",
        "inserisci",
        "seleziona", "evidenzia", "sposta", "voglio", "vorrei", "devi", "puoi", "fammi", "fai", "devo", "tipo",
        "ehm", "and", "then", "or", "but", "actually", "instead", "from", "for", "of", "on", "with", "the", "an",
        "to", "into", "until", "at", "if", "my", "your", "this", "that", "please", "uh", "um", "can", "could",
        "open", "launch", "scroll", "search", "write", "type", "click", "find", "show", "go", "select",
        "highlight",
        "move", "put", "insert", "want", "would", "like", "me", "don't", "not",

    ]
    init(_ raw: String) {
        let cleaned = raw.trimmingCharacters(in: .whitespacesAndNewlines)
        text = cleaned
        words = cleaned.lowercased().split(whereSeparator: { $0.isWhitespace })
            .map { String($0).trimmingCharacters(in: .punctuationCharacters) }.filter { !$0.isEmpty }
    }
    var normalized: String { words.joined(separator: " ") }
    var isStop: Bool {
        guard let last = words.last else { return false }
        return Self.stops.contains(normalized) || (Self.stops.contains(last) && words.dropLast().last == "no")
    }
    var incomplete: Bool {
        guard let last = words.last else { return true }
        return Self.unfinished.contains(last) && Action.shortcut(normalized) == nil
    }
    var silence: TimeInterval {
        if incomplete { return 1.65 }
        // "Google" is also the first half of "Google Chrome", "Google Drive", etc.
        if ["open google", "go to google", "launch google", "search google"].contains(normalized)
            || normalized == "apri google" || normalized == "vai su google"
        {
            return 0.65
        }
        if Action.shortcut(normalized) != nil { return 0.36 }
        if words.contains(where: {
            [
                "write", "type", "dictate", "scrivi", "digita", "search", "insert", "cerca", "cercami",
                "inserisci", "detta",
            ].contains($0)
        }) {
            return 0.76
        }
        return words.count < 4 ? 0.48 : 0.59
    }

    struct Lead: Equatable {
        let action: Action
        let count: Int
    }
    var early: Lead? {
        guard words.count >= 3,
            Set(words).isDisjoint(with: ["actually", "instead", "wait", "not", "don’t", "don't"]),
            !words.contains("anzi"), !words.contains("no"),
            !words.contains("non"), !words.contains("invece"), !words.contains("aspetta")
        else { return nil }
        for n in 2...min(5, words.count - 1) where Self.connectors.contains(words[n]) {
            if let action = Action.shortcut(words.prefix(n).joined(separator: " ")),
                [.open, .scroll].contains(action.op) || action.value == "cmd+t"
            {
                return Lead(action: action, count: n)
            }
        }
        return nil
    }

    func remaining(after lead: Lead?) -> String {
        guard let lead, words.count >= lead.count,
            Action.shortcut(words.prefix(lead.count).joined(separator: " ")) == lead.action
        else { return text }
        var start = lead.count
        while start < words.count && Self.connectors.contains(words[start]) { start += 1 }
        guard start < words.count else { return "" }
        if start == lead.count { return text }
        let parts = text.split(whereSeparator: { $0.isWhitespace }).filter {
            !String($0).trimmingCharacters(in: .punctuationCharacters).isEmpty
        }
        return parts.dropFirst(start).joined(separator: " ")
    }

    /// Keep a late self-correction instead of executing both versions.
    var corrected: String {
        guard !["write", "type", "dictate", "scrivi", "digita", "detta"].contains(words.first ?? "") else {
            return text
        }
        guard let i = words.lastIndex(where: { ["actually", "instead", "anzi", "invece", "no"].contains($0) }),
            i + 1 < words.count
        else { return text }
        let rest = words[(i + 1)...].joined(separator: " ")
        if Action.shortcut(rest) != nil { return rest }
        if ["open", "launch"].contains(words.first), Action.shortcut("open " + rest) != nil {
            return "open " + rest
        }
        if words.first == "apri", Action.shortcut("apri " + rest) != nil { return "apri " + rest }
        return text
    }
}

/// Audio time, independent of how frequently the recognizer changes its hypothesis.
struct UtteranceClock {
    private(set) var now: Double = 0
    private(set) var lastVoice: Double = 0
    private(set) var changed: Double = 0
    private var floorDB: Float = -63
    private var voicedDuration = 0.0
    private var peakDB: Float = -85
    private(set) var phrase = SpokenCommand("")

    mutating func audio(seconds: Double, db: Float) {
        now += seconds
        peakDB = max(db, peakDB - Float(seconds) * 4)
        let threshold = min(-24, max(-56, floorDB + 9, peakDB - 24))
        if db > threshold {
            voicedDuration += seconds
            if voicedDuration >= 0.027 { lastVoice = now }
        } else {
            voicedDuration = 0
        }
        let rate = db < floorDB ? 0.08 : (phrase.text.isEmpty ? 0.023 : 0.002)
        floorDB += Float(rate) * (max(-85, db) - floorDB)
    }
    mutating func transcript(_ text: String) {
        let next = SpokenCommand(text)
        if next.normalized != phrase.normalized { changed = now }
        phrase = next
    }
    var quiet: Double { now - lastVoice }
    var stable: Double { now - changed }
    var ended: Bool { !phrase.words.isEmpty && quiet >= phrase.silence && stable >= 0.15 }
}

/// Bypass the remote desktop loop only for a complete, explicitly requested search.
/// The model never gets a tool that can supply this URL.
struct LocalSearch {
    let query: String
    let url: URL
    let browser: String?

    init?(_ raw: String, opened: String?) {
        let prompt = SpokenCommand(raw)
        var terms = prompt.words
        guard let verb = terms.first, ["search", "cerca", "cercami"].contains(verb) else { return nil }
        terms.removeFirst()
        var start = 1
        var google = false
        if terms.starts(with: ["su", "google"]) || terms.starts(with: ["google", "for"]) {
            terms.removeFirst(2)
            start += 2
            google = true
        } else {
            if terms.first == "for" {
                terms.removeFirst()
                start += 1
            }
            if terms.suffix(2) == ["su", "google"] || terms.suffix(2) == ["on", "google"] {
                terms.removeLast(2)
                google = true
            }
        }
        guard google || ["Safari", "Google", "Google Chrome"].contains(opened ?? ""),
            !terms.isEmpty, !prompt.incomplete,
            Set(terms).isDisjoint(with: ["poi", "quindi", "invece", "anzi", "then", "instead", "actually"])
        else { return nil }
        let instructions = [
            "apri", "clicca", "scrivi", "invia", "salva", "seleziona", "mostrami", "dimmi", "copia", "vai",
            "leggi", "open", "click", "type", "send", "save", "select", "show", "tell", "copy", "go", "read",
            "scroll", "write", "summarize", "find", "choose", "search", "download", "share",
        ]
        guard
            !zip(terms, terms.dropFirst()).contains(where: {
                ["e", "and"].contains($0) && instructions.contains($1)
            })
        else {
            return nil
        }
        let original = raw.split(whereSeparator: { $0.isWhitespace })
        guard original.count == prompt.words.count else { return nil }
        let query = original.dropFirst(start).prefix(terms.count).joined(separator: " ").trimmingCharacters(
            in: CharacterSet(charactersIn: ".,"))
        guard (1...240).contains(query.count) else { return nil }
        var components = URLComponents(string: "https://www.google.com/search")!
        components.queryItems = [URLQueryItem(name: "q", value: query)]
        components.percentEncodedQuery = components.percentEncodedQuery?.replacingOccurrences(
            of: "+", with: "%2B")
        guard let url = components.url else { return nil }
        self.query = query
        self.url = url
        self.browser =
            opened == "Safari" ? "com.apple.Safari" : opened == "Google Chrome" ? "com.google.Chrome" : nil
    }
}
