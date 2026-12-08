import HlasCore
import Testing

@Suite("Hallucination filter")
struct HallucinationsTests {
    @Test(
        "Drops dominant stock phrases",
        arguments: [
            "Titulky vytvořil www.zelenka.cz",
            "Thanks for watching",
            "Subtitles by Amara.org",
        ]
    )
    func dropsDominantPhrase(_ text: String) {
        #expect(Hallucinations.filter(text).isEmpty)
    }

    @Test("Preserves real dictation that mentions a blocked phrase")
    func preservesRealSentence() {
        let text = "V prezentaci vysvětlím, proč fráze thanks for watching často působí neosobně a jak ji nahradit."
        #expect(Hallucinations.filter(text) == text)
    }

    @Test(
        "Drops a stock-phrase sentence appended to real dictation",
        arguments: [
            ("Zítra ráno pošlu nabídku Petrovi. Titulky vytvořil JohnyX.", "Zítra ráno pošlu nabídku Petrovi."),
            ("Zítra ráno pošlu nabídku Petrovi. Titulky vytvořil www.zelenka.cz", "Zítra ráno pošlu nabídku Petrovi."),
            ("Ahoj Petře, posílám ti podklady k nabídce. Thanks for watching! Pak ti zavolám kvůli termínu.",
             "Ahoj Petře, posílám ti podklady k nabídce. Pak ti zavolám kvůli termínu."),
        ]
    )
    func dropsAppendedCredit(input: String, expected: String) {
        #expect(Hallucinations.filter(input) == expected)
    }

    @Test("Keeps a sentence that only mentions a stock phrase")
    func keepsMentionInSentence() {
        let text = "Zítra to pošlu. Petr říkal, že titulky vytvořil Honza a že je ještě projde."
        #expect(Hallucinations.filter(text) == text)
    }
}
