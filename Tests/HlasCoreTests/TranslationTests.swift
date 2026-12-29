import Foundation
import HlasCore
import Testing

@Suite("Translation") struct TranslationTests {
    @Test func everyTargetHasAName() {
        #expect(TranslationRules.targets.contains(TranslationRules.standard))
        for code in TranslationRules.targets {
            #expect(TranslationRules.name(code) != code)
            #expect(!TranslationRules.system(code).contains("{language}"))
        }
        #expect(TranslationRules.name("cs", in: Locale(identifier: "cs")) == "čeština")
    }

    /// Dates and amounts look different in another language, links do not.
    @Test func onlyLostLinksNeedAReview() {
        #expect(!TranslationRules.needsReview("The shoot starts on January 18 for CZK 180,000.", original: "Natáčení začíná 18. 1. za 180 000 Kč."))
        #expect(!TranslationRules.needsReview("See https://hlas.dev/en, or write to a@b.cz.", original: "Mrkni na https://hlas.dev/en, nebo napiš na a@b.cz."))
        #expect(TranslationRules.needsReview("Write to me.", original: "Napiš mi na a@b.cz."))
    }
}
