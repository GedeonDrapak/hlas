import Foundation
import XCTest
@testable import Hlas

final class AgentSetupTests: XCTestCase {
    func testRegistrationIsIdempotentAndPreservesPreviousEntries() throws {
        for client in AgentClient.allCases {
            let home = URL.temporaryDirectory.appendingPathComponent(UUID().uuidString)
            defer { try? FileManager.default.removeItem(at: home) }
            let file = home.appendingPathComponent(client.relativePath)
            try FileManager.default.createDirectory(at: file.deletingLastPathComponent(), withIntermediateDirectories: true)
            let original = client == .codex ? "[mcp_servers.other]\ncommand = \"example\"" :
                #"{"mcpServers":{"other":{"command":"example"}},"extra":42}"#
            try Data(original.utf8).write(to: file)
            let command = "/Applications/Hlas.app/Contents/MacOS/Hlas"
            XCTAssertTrue(try client.connect(home: home, binary: command))
            let first = try Data(contentsOf: file)
            XCTAssertFalse(try client.connect(home: home, binary: "other"))
            XCTAssertEqual(try Data(contentsOf: file), first)
            let text = String(decoding: first, as: UTF8.self)
            XCTAssertTrue(text.contains("example"))
            XCTAssertTrue(text.contains(command))
            XCTAssertTrue(text.contains("--mcp"))
        }
    }

    func testRejectsUnlistedCommands() throws {
        let root = URL(fileURLWithPath: #filePath).deletingLastPathComponent().deletingLastPathComponent().deletingLastPathComponent()
        let data = try Data(contentsOf: root.appendingPathComponent("Resources/MCPTools.json"))
        let tools = try XCTUnwrap(JSONSerialization.jsonObject(with: data) as? [MCPStdio.Object])
        XCTAssertEqual(tools.count, 13)
        let result = try MCPStdio.command(["name":"hlas_meeting_result","arguments":["id":"capture.m4a"]], tools: tools)
        XCTAssertEqual(result.action, "meeting_result")
        XCTAssertEqual(result.id, "capture.m4a")
        XCTAssertThrowsError(try MCPStdio.command(["name":"hlas_meeting_result"], tools: tools))
        let valid = try MCPStdio.command(["name":"hlas_read", "arguments":["kind":"notes","id":"123"]], tools: tools)
        XCTAssertEqual(valid.action, "notes")
        XCTAssertThrowsError(try MCPStdio.command(["name":"hlas_list","arguments":["collection":"start_meeting"]], tools: tools))
        XCTAssertThrowsError(try MCPStdio.command(["name":"hlas_delete"], tools: tools))
    }
}
