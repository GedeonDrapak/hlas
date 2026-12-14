import Foundation
import Testing
@testable import HlasCore

@Suite struct SpeakerTranscriptTests {
    private func words(_ speaker: String, _ text: String, _ start: Double) -> [SpeakerTranscript.Word] {
        text.split(separator: " ").enumerated().map { index, word in
            let t = start + Double(index)
            return .init(local: speaker, text: String(word), start: t, end: t + 0.6)
        }
    }

    @Test func swappedLabelsAndUnmatchedVoice() throws {
        var result = SpeakerTranscript()
        result.append(words("spk:0", "Dnes máme poradu.", 350) + words("spk:1", "Pošlu ti nabídku.", 355),
                      offset: 0, boundary: 0, end: 360)
        let overlap = words("spk:1", "Dnes máme poradu.", 5.1) + words("spk:0", "Pošlu ti nabídku.", 10.1)
        let next = words("spk:1", "Bezva.", 16) + words("spk:0", "Zítra.", 17) + words("spk:2", "Děkuju.", 18)
        result.append(overlap + next, offset: 345, boundary: 360, end: 400)
        #expect(result.turns.map(\.speaker) == [1,2,1,2,3])
        #expect(result.turns.map(\.text) == ["Dnes máme poradu.", "Pošlu ti nabídku.", "Bezva.", "Zítra.", "Děkuju."])
        #expect(result.uncertain)
        var meeting = Meeting(transcript: "Test", title: "Test", duration: 400)
        meeting.turns = result.turns
        meeting.speakerNames = [1: "David"]
        let copy = try JSONDecoder().decode(Meeting.self, from: JSONEncoder().encode(meeting))
        #expect(copy.markdown(czech: true).contains("[00:06:01] David · Bezva."))
    }

    @Test func noCrossChunkGuess() {
        var result = SpeakerTranscript()
        result.append(words("spk:0", "Jen ano", 352), offset: 0, boundary: 0, end: 360)
        result.append(words("spk:0", "Jen ano", 7) + words("spk:0", "Nový hlas", 16),
                      offset: 345, boundary: 360, end: 400)
        #expect(result.turns.map(\.speaker) == [1,2])
    }

    @Test func parseAndCheckCoverage() throws {
        let input = #"{"status":"completed","steps":[{"type":"model_output","content":[{"type":"text","text":"Čau!","annotations":[{"type":"word_info","speaker":"spk:0","start_index":0,"end_index":5,"start_offset":"0.2s","end_offset":"0.8s"}]}]}]}"#
        let words = try SpeakerTranscript.parse(Data(input.utf8), duration: 2)
        #expect(words.first?.text == "Čau!")
        let broken = input.replacingOccurrences(of: "Čau!", with: "Čau! Chybí konec.")
        #expect(throws: SpeakerTranscript.Failure.self) {
            try SpeakerTranscript.parse(Data(broken.utf8), duration: 2)
        }
        let body = try GeminiTranscription.requestBody(audio: .inline(Data()), language: nil, vocabulary: [], speakers: true)
        let json = String(decoding: body, as: UTF8.self)
        #expect(json.contains("diarization_mode"))
        #expect(json.contains("timestamp_granularities"))
    }
}

extension SpeakerTranscriptTests {
    @Test func matchesEvenWhenLastMinuteEndsInSilence() {
        var result = SpeakerTranscript()
        result.append(words("a", "Jedna dvě tři", 304), offset: 0, boundary: 0, end: 360)
        result.append(words("b", "Jedna dvě tři", 4) + words("b", "čtyři", 62),
                      offset: 300, boundary: 360, end: 720)
        #expect(SpeakerTranscript.overlapSeconds == 60)
        #expect(result.turns.map(\.speaker) == [1,1])
        #expect(result.turns.map(\.text) == ["Jedna dvě tři", "čtyři"])
        #expect(!result.uncertain)
    }
}
