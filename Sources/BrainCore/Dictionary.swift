import Foundation

public struct DictEntry: Codable, Identifiable, Equatable, Sendable {
    public var id: String { term }
    public var term: String
    public var source: String          // manual | learned
    public var heardAs: [String] = []  // what whisper wrote instead
    public var added = Date()
}

public struct Correction: Codable, Hashable, Sendable {
    public var from: String, to: String
    public init(from: String, to: String) { self.from = from; self.to = to }
}

/// Personal vocabulary. Feeds whisper's initial prompt and the clean-up prompt, and grows from my edits:
/// a name I fix once, or an ordinary word I fix twice, becomes an entry (rules adapted from VoiceInk, see LearnPolicy).
public final class DictionaryStore: @unchecked Sendable {
    struct File: Codable { var entries: [DictEntry] = []; var candidates: [String: Int] = [:] }
    private let url: URL
    private let lock = NSLock()
    private var file: File
    public static let promoteAfter = 2

    public init(url: URL = BrainPaths.supportDir.appendingPathComponent("dictionary.json")) {
        self.url = url
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        file = (try? dec.decode(File.self, from: Data(contentsOf: url))) ?? File()
    }

    private func persist() {
        try? FileManager.default.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
        let enc = JSONEncoder(); enc.dateEncodingStrategy = .iso8601; enc.outputFormatting = [.prettyPrinted, .sortedKeys]
        try? enc.encode(file).write(to: url, options: .atomic)
    }

    public var entries: [DictEntry] { lock.withLock { file.entries.sorted { $0.added > $1.added } } }
    /// Corrections seen fewer times than `sightingsNeeded`, waiting for another sighting.
    public var candidates: [(Correction, Int)] {
        lock.withLock { file.candidates.compactMap { k, v in Self.split(k).map { ($0, v) } }.sorted { $0.0.to < $1.0.to } }
    }
    static func key(_ c: Correction) -> String { "\(c.from.lowercased())\u{1F}\(c.to)" }
    static func split(_ k: String) -> Correction? {
        let p = k.components(separatedBy: "\u{1F}"); return p.count == 2 ? Correction(from: p[0], to: p[1]) : nil
    }

    public func add(_ term: String, source: String = "manual", heardAs: [String] = []) {
        let term = term.trimmed
        guard !term.isEmpty else { return }
        reload()
        lock.withLock {
            if let i = file.entries.firstIndex(where: { $0.term == term }) {
                file.entries[i].heardAs = Array(Set(file.entries[i].heardAs + heardAs)).sorted()
            } else { file.entries.append(DictEntry(term: term, source: source, heardAs: heardAs)) }
        }
        persist()
    }

    public func remove(_ term: String) {
        reload()
        lock.withLock {
            file.entries.removeAll { $0.term == term }
            file.candidates = file.candidates.filter { Self.split($0.key)?.to != term }
        }
        persist()
    }

    /// Sightings needed before a correction becomes an entry. A name or identifier (a capital after the first letter,
    /// or a digit: DHL, Founder-Mode, GPT4) is learned on the first fix, as VoiceInk does; an ordinary word needs two.
    public static func sightingsNeeded(for term: String) -> Int {
        term.dropFirst().contains(where: \.isUppercase) || term.contains(where: \.isNumber) ? 1 : promoteAfter
    }

    /// Counts corrections; returns the entries that crossed the threshold with this call.
    @discardableResult
    public func record(_ corrections: [Correction]) -> [DictEntry] {
        guard !corrections.isEmpty else { return [] }
        reload()      // another running copy of the app may have written since this one loaded
        var promoted: [String] = []
        lock.withLock {
            for c in corrections {
                file.candidates[Self.key(c), default: 0] += 1
                guard file.candidates[Self.key(c)]! >= Self.sightingsNeeded(for: c.to) else { continue }
                file.candidates[Self.key(c)] = nil
                promoted.append(c.to)
                if let i = file.entries.firstIndex(where: { $0.term == c.to }) {
                    file.entries[i].heardAs = Array(Set(file.entries[i].heardAs + [c.from.lowercased()])).sorted()
                } else { file.entries.append(DictEntry(term: c.to, source: "learned", heardAs: [c.from.lowercased()])) }
            }
        }
        persist()
        return entries.filter { promoted.contains($0.term) }
    }

    /// Re-reads the file so a write merges with what is on disk instead of replacing it with an old copy.
    private func reload() {
        let dec = JSONDecoder(); dec.dateDecodingStrategy = .iso8601
        guard let disk = try? dec.decode(File.self, from: Data(contentsOf: url)) else { return }
        lock.withLock { file = disk }
    }

    /// Whisper's initial prompt biases spelling. It holds roughly 220 tokens, so newest terms win.
    public func whisperPrompt() -> String? {
        var terms: [String] = []; var chars = 0
        for e in entries { if chars + e.term.count > 560 { break }; terms.append(e.term); chars += e.term.count + 2 }
        return terms.isEmpty ? nil : terms.joined(separator: ", ") + "."
    }

    public func promptLines() -> [String] {
        entries.prefix(300).map { $0.heardAs.isEmpty ? $0.term : "\($0.term) (sometimes transcribed as: \($0.heardAs.joined(separator: ", ")))" }
    }

    /// Deterministic fix for known mishearings of names and technical terms, so it also works with no model.
    /// Limited to targets that look like proper nouns or identifiers, to keep ordinary words untouched.
    public func applyKnownFixes(to text: String) -> String {
        var out = text
        for e in entries where e.term.contains(where: { $0.isUppercase || $0.isNumber }) {
            for wrong in e.heardAs where wrong.count >= 3 {
                let pattern = "(?i)(?<![\\p{L}\\p{N}])\(NSRegularExpression.escapedPattern(for: wrong))(?![\\p{L}\\p{N}])"
                out = out.replacingOccurrences(of: pattern, with: NSRegularExpression.escapedTemplate(for: e.term), options: .regularExpression)
            }
        }
        return out
    }
}

// MARK: - Learning from edits

public enum EditDiff {
    struct Token { let text: String; let norm: String; let range: Range<String.Index> }

    static func tokens(_ s: String) -> [Token] {
        var out: [Token] = []
        var i = s.startIndex
        while i < s.endIndex {
            while i < s.endIndex, s[i].isWhitespace { i = s.index(after: i) }
            let start = i
            while i < s.endIndex, !s[i].isWhitespace { i = s.index(after: i) }
            if start < i {
                let word = String(s[start..<i]).trimmingCharacters(in: .punctuationCharacters.union(.symbols))
                out.append(Token(text: word, norm: word.lowercased(), range: start..<i))
            }
        }
        return out
    }

    public static func levenshtein(_ a: String, _ b: String) -> Int {
        let a = Array(a), b = Array(b)
        if a.isEmpty { return b.count }; if b.isEmpty { return a.count }
        var prev = Array(0...b.count), cur = [Int](repeating: 0, count: b.count + 1)
        for i in 1...a.count {
            cur[0] = i
            for j in 1...b.count { cur[j] = min(prev[j] + 1, cur[j - 1] + 1, prev[j - 1] + (a[i - 1] == b[j - 1] ? 0 : 1)) }
            swap(&prev, &cur)
        }
        return prev[b.count]
    }

    /// A replaced span is learned only if it passes VoiceInk's rules (up to three words, no comma, not function words,
    /// an inflection or a contraction) and still sounds like what was dictated: an edit that shares under 40% of its
    /// letters is a rephrase. VoiceInk has no such check but asks the user or an AI instead; brain-input learns silently.
    static func isWordFix(from f: String, to t: String) -> Bool {
        guard !f.isEmpty, !t.isEmpty, LearnPolicy.accepts(source: f, destination: t) else { return false }
        // "Hello" → "it.Hello": the field ran two sentences together, nothing was corrected.
        let lf = f.lowercased(), lt = t.lowercased()
        if lt != lf, lt.hasSuffix(lf) || lt.hasPrefix(lf), let joint = lt.hasSuffix(lf) ? lt.dropLast(lf.count).last : lt.dropFirst(lf.count).first,
           joint.isPunctuation { return false }
        let dist = levenshtein(lf, lt)
        return dist > 0 && Double(dist) <= Double(max(f.count, t.count)) * 0.6
    }

    /// Finds what became of `inserted` inside the field's current value.
    /// Returns nil when the text is gone or unrecognisable (sent, deleted, another field).
    public static func compare(inserted: String, field: String) -> (finalText: String, corrections: [Correction])? {
        let a = tokens(inserted), b = tokens(field)
        guard !a.isEmpty, !b.isEmpty, b.count <= 6000 else { return nil }
        // Longest common subsequence over normalised words.
        var dp = [[Int32]](repeating: [Int32](repeating: 0, count: b.count + 1), count: a.count + 1)
        for i in stride(from: a.count - 1, through: 0, by: -1) {
            for j in stride(from: b.count - 1, through: 0, by: -1) {
                dp[i][j] = a[i].norm == b[j].norm && !a[i].norm.isEmpty ? dp[i + 1][j + 1] + 1 : max(dp[i + 1][j], dp[i][j + 1])
            }
        }
        var pairs: [(Int, Int)] = []
        var i = 0, j = 0
        while i < a.count, j < b.count {
            if a[i].norm == b[j].norm, !a[i].norm.isEmpty { pairs.append((i, j)); i += 1; j += 1 }
            else if dp[i + 1][j] >= dp[i][j + 1] { i += 1 } else { j += 1 }
        }
        guard let first = pairs.first, let last = pairs.last, Double(pairs.count) >= Double(a.count) * 0.6 else { return nil }
        let start = max(0, first.1 - first.0), end = min(b.count - 1, last.1 + (a.count - 1 - last.0))
        let finalText = String(field[b[start].range.lowerBound..<b[end].range.upperBound])

        var corrections: [Correction] = []
        // Words replaced between two anchors: a vocabulary fix if short and similar-sounding (not a rephrase).
        let anchors = [(-1, start - 1)] + pairs + [(a.count, end + 1)]
        for (p, q) in zip(anchors, anchors.dropFirst()) {
            let from = (p.0 + 1..<q.0).map { a[$0].text }, to = (p.1 + 1..<q.1).map { b[$0].text }
            let f = from.joined(separator: " "), t = to.joined(separator: " ")
            if isWordFix(from: f, to: t) { corrections.append(Correction(from: f, to: t)) }
        }
        // Same word, new casing: learn brand-style capitals (GitHub, iOS, API), ignore sentence starts.
        for (x, y) in pairs where a[x].text != b[y].text {
            let t = b[y].text
            if t.dropFirst().contains(where: \.isUppercase) { corrections.append(Correction(from: a[x].text, to: t)) }
        }
        return (finalText, corrections)
    }
}

/// Watches what happens to an insertion: a few seconds later, and again at the next dictation.
public actor EditLearner {
    private let reader: ContextReader
    private let dictionary: DictionaryStore
    private let setFinal: @Sendable (String, String) async -> Void
    private var pending: DictationRecord?
    private var counted = Set<Correction>()

    public init(reader: ContextReader, dictionary: DictionaryStore, setFinal: @escaping @Sendable (String, String) async -> Void) {
        self.reader = reader; self.dictionary = dictionary; self.setFinal = setFinal
    }

    public func track(_ rec: DictationRecord) { pending = rec; counted = [] }

    /// Reads the focused field back and learns from the difference. Returns newly promoted entries.
    @discardableResult
    public func check() async -> [DictEntry] {
        guard let rec = pending else { return [] }
        let ctx = await reader.currentContext()
        guard ctx.bundleID == rec.context.bundleID, let field = await reader.focusedFieldText(),
              let diff = EditDiff.compare(inserted: rec.inserted, field: field) else { return [] }
        if diff.finalText != rec.inserted { await setFinal(rec.id, diff.finalText) }
        let fresh = diff.corrections.filter { !counted.contains($0) }   // one vote per dictation
        counted.formUnion(fresh)
        return dictionary.record(fresh)
    }
}
