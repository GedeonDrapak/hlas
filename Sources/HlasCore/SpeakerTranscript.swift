import Foundation

/// Speaker identifiers are scoped to one request. A new recording always
/// starts with an empty map. No voice profiles are created.
public struct SpeakerTranscript: Sendable {
    public struct Turn: Codable, Equatable, Sendable {
        public let speaker: Int
        public let start: Double
        public var text: String
    }
    public struct Word: Sendable {
        let local: String
        let text: String
        let start: Double
        let end: Double
        var token: String { text.lowercased().filter { $0.isLetter || $0.isNumber } }
    }
    public enum Failure: LocalizedError {
        case incomplete
        public var errorDescription: String? {
            "Speaker details are incomplete. Audio is saved. Turn off speaker labels to retry as plain text."
        }
    }

    private struct Reply: Decodable {
        struct Step: Decodable {
            struct Part: Decodable {
                struct Annotation: Decodable {
                    let type: String?
                    let text: String?
                    let speaker: String?
                    let start_offset: String?
                    let end_offset: String?
                    let start_index: Int?
                    let end_index: Int?
                }
                let type: String?
                let text: String?
                let annotations: [Annotation]?
            }
            let type: String?
            let content: [Part]?
        }
        let steps: [Step]?
    }

    public static func parse(_ data: Data, duration: Double) throws -> [Word] {
        let original = try GeminiTranscription.transcript(from: data)
        let reply = try JSONDecoder().decode(Reply.self, from: data)
        var words = [Word]()
        func seconds(_ value: String?) -> Double? {
            guard let value else { return nil }
            return Double(value.hasSuffix("s") ? String(value.dropLast()) : value)
        }
        for step in reply.steps ?? [] where step.type == "model_output" {
            for part in step.content ?? [] where part.type == "text" {
                let bytes = Array((part.text ?? "").utf8)
                for a in part.annotations ?? [] where a.type == "word_info" {
                    guard let who = a.speaker, !who.isEmpty,
                          let start = seconds(a.start_offset), let end = seconds(a.end_offset),
                          start >= 0, end >= start, end <= duration + 1 else { throw Failure.incomplete }
                    var text = a.text ?? ""
                    if text.isEmpty, let lo = a.start_index, let hi = a.end_index,
                       lo >= 0, hi > lo, hi <= bytes.count {
                        text = String(decoding: bytes[lo..<hi], as: UTF8.self)
                    }
                    guard !text.isEmpty else { throw Failure.incomplete }
                    words.append(Word(local: who, text: text, start: start, end: end))
                }
            }
        }
        let content = original.filter { $0.isLetter || $0.isNumber }.count
        guard !words.isEmpty || original.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty,
              words.reduce(0, { $0 + $1.token.count }) * 10 >= content * 9 else { throw Failure.incomplete }
        return words
    }

    public static let overlapSeconds = 60
    private struct Anchor: Sendable {
        let token: String
        let start: Double
        let speaker: Int
    }
    private var anchors = [Anchor]()
    private var next = 1
    public private(set) var turns = [Turn]()
    public private(set) var uncertain = false
    public init() {}

    public mutating func addLocal(speaker: Int, start: Double, text: String) {
        turns.append(Turn(speaker: speaker, start: start, text: text))
    }

    public mutating func append(_ words: [Word], offset: Double, boundary: Double, end: Double) {
        var votes = [String: [Int: Int]]()
        var used = Set<Int>()
        for word in words where offset + word.start < boundary && !word.token.isEmpty {
            let time = offset + word.start
            let matches = anchors.indices.filter {
                !used.contains($0) && anchors[$0].token == word.token && abs(anchors[$0].start-time) < 0.4
            }
            if matches.count == 1, let i = matches.first {
                used.insert(i)
                votes[word.local, default: [:]][anchors[i].speaker, default: 0] += 1
            }
        }
        var map = [String: Int]()
        for (local, counts) in votes {
            guard let best = counts.max(by: { $0.value < $1.value }), best.value >= 3,
                  best.value * 5 >= counts.values.reduce(0,+) * 4,
                  !votes.contains(where: { $0.key != local && ($0.value[best.key] ?? 0) >= 3 }) else { continue }
            map[local] = best.key
        }
        anchors.removeAll(keepingCapacity: true)
        for word in words {
            let time = offset + word.start
            guard time >= boundary, time < end else { continue }
            if map[word.local] == nil {
                if boundary > 0 && !turns.isEmpty { uncertain = true }
                map[word.local] = next
                next += 1
            }
            guard let speaker = map[word.local] else { continue }
            let text = word.text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !text.isEmpty else { continue }
            if let last = turns.last, last.speaker == speaker, time-last.start < 45 {
                let space = text.first.map { ",.!?:;)]".contains($0) } == true ? "" : " "
                turns[turns.count-1].text += space + text
            } else {
                turns.append(Turn(speaker: speaker, start: time, text: text))
            }
            if time >= end - Double(Self.overlapSeconds) - 1 { anchors.append(Anchor(token: word.token, start: time, speaker: speaker)) }
        }
    }
}
