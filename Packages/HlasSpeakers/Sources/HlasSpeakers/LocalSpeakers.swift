import Foundation
import FluidAudio

public struct VoiceSpan: Sendable {
    public let voice: String
    public let start: Double
    public let end: Double
}

/// FluidAudio is used only here. Serialize access to its global network
/// switch. Only an explicit installation may contact the model host.
public actor LocalSpeakers {
    public static let shared = LocalSpeakers()
    private var loading = false
    private let directory = URL.applicationSupportDirectory.appendingPathComponent("Hlas/SpeakerModels")

    private func models(download: Bool) async throws -> OfflineDiarizerModels {
        guard !loading else { throw CocoaError(.fileLocking) }
        loading = true
        ModelHub.offlineMode = !download
        defer { ModelHub.offlineMode = true; loading = false }
        return try await OfflineDiarizerModels.load(from: directory)
    }

    public func install() async throws {
        _ = try await models(download: true)
    }

    public func analyze(_ url: URL) async throws -> [VoiceSpan] {
        let manager = OfflineDiarizerManager(config: .default)
        let loaded = try await models(download: false)
        manager.initialize(models: loaded)
        try Task.checkCancellation()
        let result = try await manager.process(url)
        return result.segments.map {
            VoiceSpan(voice: $0.speakerId, start: Double($0.startTimeSeconds), end: Double($0.endTimeSeconds))
        }
    }
}
