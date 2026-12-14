import Foundation
import XCTest
@testable import Hlas

final class KeyRestoreTests: XCTestCase {
    func testUpgradeReadsEveryProviderWithoutRewritingKeys() throws {
        for engine in EngineKind.allCases where engine != .local {
            let name = UUID().uuidString
            let d = try XCTUnwrap(UserDefaults(suiteName: name))
            defer { d.removePersistentDomain(forName: name) }
            d.set("obsolete", forKey: engine.rawValue + "APIKey")
            for _ in 1...2 {
                let value = KeyRestore.load(engine, defaults: d, read: { account in
                    XCTAssertEqual(account, engine.rawValue)
                    return .found("fixture")
                }, write: { _, _ in XCTFail("Unexpected key write"); return false })
                guard case .found("fixture") = value else { return XCTFail("Saved key not restored") }
            }
        }
    }

    func testLockedStoreCannotTriggerMigration() throws {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        d.set("legacy", forKey: "groqAPIKey")
        let result = KeyRestore.load(.groq, defaults: d, read: { _ in .unavailable },
                                     write: { _,_ in XCTFail("Unexpected write"); return false })
        guard case .unavailable = result else { return XCTFail("Locked store treated as empty") }
        XCTAssertEqual(d.string(forKey: "groqAPIKey"), "legacy")
    }

    func testLegacyCopyNeedsMatchingReadback() throws {
        let name = UUID().uuidString
        let d = try XCTUnwrap(UserDefaults(suiteName: name))
        defer { d.removePersistentDomain(forName: name) }
        for match in [false, true] {
            d.set("fixture", forKey: "openaiAPIKey")
            var saved: KeychainStore.Read = .missing
            _ = KeyRestore.load(.openai, defaults: d, read: { _ in saved }, write: { key, account in
                XCTAssertEqual(account, "openai")
                saved = .found(match ? key : "mismatch")
                return true
            })
            XCTAssertEqual(d.string(forKey: "openaiAPIKey"), match ? nil : "fixture")
        }
    }
}
