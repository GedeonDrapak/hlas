import AppKit
import Darwin
import Foundation
import HlasCore

/// The optional MCP adapter has no network listener. A private Unix socket
/// carries a single bounded JSON command per connection, on the same Mac.
@MainActor final class LocalControl: ObservableObject {
    static let shared = LocalControl()
    static let folder = URL.applicationSupportDirectory.appendingPathComponent("Hlas/Control")
    @Published private(set) var enabled = false
    @Published private(set) var error = ""
    var handler: ((Command) async throws -> Any)?
    private var listener: DispatchSourceRead?
    private var session = UUID()
    private var pending = 0

    struct Command: Codable {
        let action: String
        var id: String?
        var value: String?
        var offset: Int?
        var limit: Int?
    }
    struct Failure: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    /// On unless the user turned it off. Controls work at once; reading text
    /// is a separate permission that Hlas asks for the first time it is needed.
    static var wanted: Bool { UserDefaults.standard.object(forKey: "enableLocalMCP") as? Bool ?? true }

    func startByDefault() {
        guard Self.wanted, !enabled else { return }
        do { try listen(); enabled = true }
        catch { self.error = "Unable to start local control. " + error.localizedDescription }
    }

    func setEnabled(_ on: Bool) {
        guard on != enabled else { return }
        error = ""
        if on {
            do { try listen() }
            catch { self.error = "Unable to start local control. " + error.localizedDescription; return }
        } else {
            session = UUID()
            listener?.cancel()
            listener = nil
            unlink(Self.folder.appendingPathComponent("mcp.sock").path)
        }
        let defaults = UserDefaults.standard
        enabled = on
        defaults.set(on, forKey: "enableLocalMCP")
    }

    private func listen() throws {
        let fm = FileManager.default
        try fm.createDirectory(at: Self.folder, withIntermediateDirectories: true, attributes: [.posixPermissions: 0o700])
        let attrs = try fm.attributesOfItem(atPath: Self.folder.path)
        guard attrs[.type] as? FileAttributeType == .typeDirectory,
              (attrs[.ownerAccountID] as? NSNumber)?.uint32Value == getuid() else { throw Failure("Invalid control directory.") }
        try fm.setAttributes([.posixPermissions: 0o700], ofItemAtPath: Self.folder.path)
        let path = Self.folder.appendingPathComponent("mcp.sock").path
        var address = sockaddr_un()
        address.sun_family = sa_family_t(AF_UNIX)
        let length = MemoryLayout<sockaddr_un>.size
        address.sun_len = UInt8(length)
        guard path.utf8.count < MemoryLayout.size(ofValue: address.sun_path) else { throw Failure("Socket path too long.") }
        withUnsafeMutableBytes(of: &address.sun_path) { $0.copyBytes(from: path.utf8CString.map { UInt8(bitPattern: $0) }) }
        let fd = socket(AF_UNIX, SOCK_STREAM, 0)
        guard fd >= 0 else { throw Failure("Socket unavailable.") }
        var started = false
        defer { if !started { close(fd) } }
        if let old = try? fm.attributesOfItem(atPath: path) {
            guard old[.type] as? FileAttributeType == .typeSocket else { throw Failure("Unexpected file at socket path.") }
            let connected = withUnsafePointer(to: &address) { ptr in
                ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.connect(fd, $0, socklen_t(length)) }
            }
            guard connected != 0, errno == ECONNREFUSED else { throw Failure("Another Hlas instance is active.") }
            unlink(path)
        }
        let result = withUnsafePointer(to: &address) { ptr in
            ptr.withMemoryRebound(to: sockaddr.self, capacity: 1) { Darwin.bind(fd, $0, socklen_t(length)) }
        }
        guard result == 0, chmod(path, 0o600) == 0, Darwin.listen(fd, 4) == 0,
              fcntl(fd, F_SETFL, O_NONBLOCK) != -1 else { throw Failure("Could not bind the local socket.") }
        let source = DispatchSource.makeReadSource(fileDescriptor: fd, queue: .main)
        let current = session
        source.setEventHandler { [weak self] in
            guard let self, self.session == current else { return }
            let client = accept(fd, nil, nil)
            guard client >= 0 else { return }
            var uid: uid_t = 0, gid: gid_t = 0
            guard getpeereid(client, &uid, &gid) == 0, uid == getuid(), self.pending < 4 else {
                close(client); return
            }
            self.pending += 1
            Task {
                defer { self.pending -= 1; close(client) }
                let cmd = await Task.detached { Self.receive(client) }.value
                guard let cmd, self.enabled, current == self.session, let handler = self.handler else { return }
                let data: Data
                do {
                    let result = try await handler(cmd)
                    data = try JSONSerialization.data(withJSONObject: ["result": result])
                } catch {
                    data = (try? JSONSerialization.data(withJSONObject: ["error": error.localizedDescription])) ?? Data()
                }
                guard current == self.session else { return }
                await Task.detached { Self.sendReply(data, to: client) }.value
            }
        }
        source.setCancelHandler { close(fd) }
        listener = source
        started = true
        source.resume()
    }

    private nonisolated static func receive(_ fd: Int32) -> Command? {
        var timeout = timeval(tv_sec: 3, tv_usec: 0)
        var one: Int32 = 1
        guard fcntl(fd, F_SETFL, 0) != -1,
              setsockopt(fd, SOL_SOCKET, SO_NOSIGPIPE, &one, 4) == 0,
              setsockopt(fd, SOL_SOCKET, SO_RCVTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0,
              setsockopt(fd, SOL_SOCKET, SO_SNDTIMEO, &timeout, socklen_t(MemoryLayout<timeval>.size)) == 0 else { return nil }
        var data = Data(), buffer = [UInt8](repeating: 0, count: 2048)
        while data.count < 8192 {
            let n = Darwin.read(fd, &buffer, 2048)
            guard n > 0 else { return nil }
            data.append(contentsOf: buffer.prefix(n))
            if data.last == 10 && data.count <= 8192 { return try? JSONDecoder().decode(Command.self, from: data) }
        }
        return nil
    }

    private nonisolated static func sendReply(_ data: Data, to fd: Int32) {
        data.withUnsafeBytes { bytes in
            var offset = 0
            while offset < bytes.count {
                let sent = Darwin.write(fd, bytes.baseAddress!.advanced(by: offset), bytes.count - offset)
                guard sent > 0 else { return }
                offset += sent
            }
        }
    }
}
