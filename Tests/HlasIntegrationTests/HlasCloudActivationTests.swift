import Foundation
import Testing
@testable import Hlas

/// hlas://activate links can come from any web page: they must never switch
/// the engine or replace a licence without asking.
@Suite("Hlas Cloud activation link")
struct HlasCloudActivationTests {
    let key = "hlas_ABCDE-FGHIJ-KLMNO-PQRST-UVWXY"
    let other = "hlas_00000-11111-22222-33333-44444"

    @Test func asksBeforeFirstActivation() throws {
        let q = try #require(HlasCloud.activationQuestion(key: key, stored: "", cloudSelected: false))
        #expect(q.title.contains("...UVWXY"))
    }

    @Test func asksBeforeReplacingAnotherLicence() throws {
        let q = try #require(HlasCloud.activationQuestion(key: key, stored: other, cloudSelected: true))
        #expect(q.title.contains("...44444") && q.title.contains("...UVWXY"))
    }

    @Test func asksBeforeSwitchingEngineWithTheSameKey() {
        #expect(HlasCloud.activationQuestion(key: key, stored: key, cloudSelected: false) != nil)
    }

    @Test func nothingToAskWhenNothingChanges() {
        #expect(HlasCloud.activationQuestion(key: key, stored: key, cloudSelected: true) == nil)
    }
}

@Test func buyingWithoutTheServerStillOpensOurCheckoutInTheUsersLanguage() throws {
    let url = HlasCloud.buyURL
    #expect(url.scheme == "https" && url.host == "api.hlas.dev" && url.path == "/buy")
    let language = try #require(URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first { $0.name == "l" }?.value)
    #expect(language.count >= 2)
}

/// Asks the live server: set HLAS_LIVE_CHECKOUT=1. Opens a checkout page nobody pays.
@Test(.enabled(if: ProcessInfo.processInfo.environment["HLAS_LIVE_CHECKOUT"] == "1"))
func liveCheckoutIsAStripePage() async {
    #expect(await HlasCloud.checkoutURL(key: "").host == "checkout.stripe.com")
}
