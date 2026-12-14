import Foundation
import CWhisper
import HlasCore

enum OfflineModel: String, Sendable {
    case turbo, large
    static var selected: Self {
        if let testPath = ProcessInfo.processInfo.environment["HLAS_MODEL_PATH"] {
            return URL(fileURLWithPath: testPath).lastPathComponent == Self.large.name ? .large : .turbo
        }
        return Self(rawValue: UserDefaults.standard.string(forKey: "offlineModel") ?? "") ?? .turbo
    }
    var name: String { self == .large ? "ggml-large-v3-q5_0.bin" : LocalWhisper.modelName }
    var size: String { self == .large ? "1.08 GB" : "574 MB" }
    var bytes: Int64 { self == .large ? 1_081_140_203 : LocalWhisper.modelByteCount }
    var file: URL { LocalWhisper.modelDir.appendingPathComponent(name) }
}

struct PreferredWhisper: Transcriber {
    let codes: [String]
    var engine = LocalTranscriberHolder.shared
    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try await engine.transcribe(samples: samples, language: language, prompt: prompt, priming: true,
                                    keepAlive: keepAlive, preferred: codes)
    }
    func transcribeWithoutPrompt(samples: [Float], language: String?, keepAlive: Double) async throws -> String {
        try await engine.transcribe(samples: samples, language: language, prompt: nil, priming: false,
                                    keepAlive: keepAlive, preferred: codes)
    }
    func unload() { engine.unload() }
}

/// whisper.cpp engine. The model loads on first use and is freed after
/// `modelKeepAliveSeconds` of inactivity, so idle RAM stays near zero.
final class LocalWhisper: Transcriber, @unchecked Sendable {
    private var loadedURL: URL?
    private var ctx: OpaquePointer?
    private var idleTimer: DispatchSourceTimer?
    private var memoryPressure: DispatchSourceMemoryPressure?
    private let queue = DispatchQueue(label: "hlas.whisper", qos: .userInitiated)

    static let modelDir: URL = {
        let dir = FileManager.default.urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Hlas/models", isDirectory: true)
        try? FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true)
        return dir
    }()

    static let modelName = "ggml-large-v3-turbo-q5_0.bin"
    static let modelByteCount: Int64 = 574_041_195
    /// HLAS_MODEL_PATH points tests at a model outside Application Support.
    static var modelURL: URL {
        ProcessInfo.processInfo.environment["HLAS_MODEL_PATH"].map { URL(fileURLWithPath: $0) }
            ?? OfflineModel.selected.file
    }
    static var modelExists: Bool {
        Int64((try? modelURL.resourceValues(forKeys: [.fileSizeKey]).fileSize) ?? 0) == OfflineModel.selected.bytes
    }

    func prepare(keepAlive: Double) {
        guard Self.modelExists else { return }
        queue.async { [self] in
            cancelUnload()
            monitorMemoryPressure()
            let began = ContinuousClock.now
            if loadedURL != Self.modelURL { freeModel() }
            if ctx == nil {
                var params = whisper_context_default_params()
                params.use_gpu = true; params.flash_attn = true
                let url = Self.modelURL
                loadedURL = url
                ctx = whisper_init_from_file_with_params(url.path, params)
                Log.write("local prefetch: elapsed=\(began.duration(to: .now))")
            }
            scheduleUnload(after: keepAlive)
        }
    }

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try await transcribe(samples: samples, language: language, prompt: prompt, priming: true, keepAlive: keepAlive)
    }

    func transcribeWithoutPrompt(samples: [Float], language: String?, keepAlive: Double) async throws -> String {
        try await transcribe(samples: samples, language: language, prompt: nil, priming: false, keepAlive: keepAlive)
    }

    fileprivate func transcribe(samples: [Float], language: String?, prompt: String?, priming: Bool,
                            keepAlive: Double, preferred: [String] = []) async throws -> String {
        guard Self.modelExists else {
            throw NSError(domain: "Hlas", code: 404, userInfo: [
                NSLocalizedDescriptionKey: "Model not downloaded - open Settings"
            ])
        }
        let token = CancellationToken()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                queue.async { [self] in
                    cancelUnload()
                    do {
                        try token.check()
                        monitorMemoryPressure()
                        let began = ContinuousClock.now
                        let cold = ctx == nil
                        let ranges = PreferredLanguages.whisperRanges(samples, detectLanguage: language == nil)
                        var parts: [String] = []
                        for range in ranges {
                            try token.check()
                            let part = try run(samples: ranges.count == 1 ? samples : Array(samples[range]),
                                               language: language, prompt: prompt, priming: priming, preferred: preferred, token: token)
                            let value = part.trimmingCharacters(in: .whitespacesAndNewlines)
                            if !value.isEmpty { parts.append(value) }
                        }
                        let text = parts.joined(separator: " ")
                        try token.check()
                        Log.write("local inference: cold=\(cold) elapsed=\(began.duration(to: .now))")
                        scheduleUnload(after: keepAlive)
                        continuation.resume(returning: text)
                    } catch {
                        scheduleUnload(after: keepAlive)
                        continuation.resume(throwing: error)
                    }
                }
            }
        } onCancel: { token.cancel() }
    }

    private func run(samples: [Float], language: String?, prompt: String?, priming usePriming: Bool,
                     preferred: [String], token: CancellationToken) throws -> String {
        if loadedURL != Self.modelURL { freeModel() }
        if ctx == nil {
            var cparams = whisper_context_default_params()
            cparams.use_gpu = true
            cparams.flash_attn = true
            let url = Self.modelURL
            loadedURL = url
            ctx = whisper_init_from_file_with_params(url.path, cparams)
        }
        guard let ctx else {
            throw NSError(domain: "Hlas", code: 500, userInfo: [
                NSLocalizedDescriptionKey: "Failed to load model"
            ])
        }

        // Beam search: measurably better Czech than greedy, near-zero cost on
        // Metal (benchmarked ~1.1-1.5s for 11s audio on M1 Pro either way).
        var params = whisper_full_default_params(WHISPER_SAMPLING_BEAM_SEARCH)
        params.beam_search.beam_size = 5
        params.print_progress = false
        params.print_realtime = false
        params.print_special = false
        params.print_timestamps = false
        params.no_timestamps = true
        params.translate = false
        params.suppress_blank = true
        params.temperature = 0
        params.n_threads = Int32(max(2, min(6, ProcessInfo.processInfo.activeProcessorCount - 2)))

        var language = language
        var fullMelReady = false
        if language == nil && preferred.count > 1 {
            let ids = preferred.map { ($0, Int(whisper_lang_id($0))) }.filter { $0.1 >= 0 }
            var scores = [Float](repeating: 0, count: Int(whisper_lang_max_id()) + 1)
            let count = min(samples.count, 30 * 16_000)
            guard whisper_pcm_to_mel(ctx, samples, Int32(count), params.n_threads) == 0,
                  whisper_lang_auto_detect(ctx, 0, params.n_threads, &scores) >= 0 else {
                throw NSError(domain: "Hlas", code: 500, userInfo: [NSLocalizedDescriptionKey: "Language detection failed."])
            }
            language = ids.max { scores[$0.1] < scores[$1.1] }?.0
            // No intervening model calls are possible on the serial queue.
            // Longer clips only analyzed the first window. Recompute those
            // normally to include all samples in log-mel normalization.
            fullMelReady = count == samples.count && language != nil
            try token.check()
        }
        let langHolder = strdup(language ?? "auto")
        defer { free(langHolder) }
        params.language = UnsafePointer(langHolder)

        // Priming prompt (VoiceInk technique): a well-formed sentence in the
        // target language steers diacritics + punctuation; custom vocabulary
        // is appended so names/jargon decode correctly.
        let priming: String
        switch language {
        case "cs": priming = "Toto je přesný přepis mluveného projevu se správnou diakritikou, interpunkcí a velkými písmeny."
        case "sk": priming = "Toto je presný prepis hovoreného prejavu so správnou diakritikou a interpunkciou."
        case "en": priming = "This is an accurate transcript with proper punctuation and capitalization."
        default: priming = ""
        }
        let fullPrompt = [usePriming ? priming : "", prompt ?? ""].filter { !$0.isEmpty }.joined(separator: " ")
        let promptHolder = fullPrompt.isEmpty ? nil : strdup(fullPrompt)
        defer { promptHolder.map { free($0) } }
        if let promptHolder { params.initial_prompt = UnsafePointer(promptHolder) }

        try token.check()
        params.abort_callback = { context in
            guard let context else { return false }
            return Unmanaged<CancellationToken>.fromOpaque(context).takeUnretainedValue().isCancelled
        }
        params.abort_callback_user_data = Unmanaged.passUnretained(token).toOpaque()
        var status = fullMelReady ? hlas_whisper_full_detected(ctx, params) : HLAS_ENCODER_UNAVAILABLE
        if status == HLAS_ENCODER_UNAVAILABLE {
            status = samples.withUnsafeBufferPointer { buf in
                whisper_full(ctx, params, buf.baseAddress, Int32(buf.count))
            }
        }
        try token.check()
        guard status == 0 else {
            throw NSError(domain: "Hlas", code: Int(status), userInfo: [
                NSLocalizedDescriptionKey: "Transcription failed (\(status))"
            ])
        }

        var text = ""
        for i in 0..<whisper_full_n_segments(ctx) {
            if let seg = whisper_full_get_segment_text(ctx, i) {
                text += String(cString: seg)
            }
        }
        return text
    }

    func releaseAfter(_ seconds: Double) { queue.async { [self] in scheduleUnload(after: seconds) } }

    private func monitorMemoryPressure() {
        guard memoryPressure == nil else { return }
        let source = DispatchSource.makeMemoryPressureSource(eventMask: [.warning, .critical], queue: queue)
        source.setEventHandler { [weak self] in self?.freeModel() }
        source.resume()
        memoryPressure = source
    }

    deinit {
        idleTimer?.cancel()
        memoryPressure?.cancel()
        if let ctx { whisper_free(ctx) }
    }

    private func cancelUnload() {
        idleTimer?.cancel()
        idleTimer = nil
    }

    private func scheduleUnload(after seconds: Double) {
        cancelUnload()
        guard seconds >= 0, ctx != nil else { return }
        let timer = DispatchSource.makeTimerSource(queue: queue)
        timer.schedule(deadline: .now() + seconds, leeway: .milliseconds(100))
        timer.setEventHandler { [weak self] in self?.freeModel() }
        idleTimer = timer
        timer.resume()
    }

    private func freeModel() {
        cancelUnload()
        guard let ctx else { return }
        whisper_free(ctx)
        self.ctx = nil
        loadedURL = nil
        Log.write("local model unloaded")
    }

    func unload() { queue.async { [self] in freeModel() } }
    /// For quitting: ggml's Metal device aborts in its exit-time destructor
    /// while a model is still loaded, so free it before the process exits.
    func unloadAndWait() { queue.sync { freeModel() } }
}

/// Single shared instance so repeated dictations reuse the loaded model.
enum LocalTranscriberHolder {
    static let shared = LocalWhisper()
}

/// Downloads the quantized turbo model from Hugging Face with progress.
@MainActor
final class ModelDownloader: NSObject, ObservableObject, URLSessionDownloadDelegate {
    @Published var progress: Double = 0
    @Published var downloading = false
    @Published var error: String?

    static let remote = URL(string:
        "https://huggingface.co/ggerganov/whisper.cpp/resolve/main/ggml-large-v3-turbo-q5_0.bin")!
    nonisolated private static let expectedSHA256 = "394221709cd5ad1f40c46e6031ca61bce88931e6e088c188294c6d5a55ffa7e2"
    nonisolated private static let largeSHA256 = "d75795ecff3f83b5faa89d1900604ad8c780abd5739fae406de19f23ecd98ad1"

    private var session: URLSession!
    private var task: URLSessionDownloadTask?

    func start() {
        guard !downloading else { return }
        downloading = true
        error = nil
        progress = 0
        let model = OfflineModel.selected
        let delegateQueue = OperationQueue()
        delegateQueue.qualityOfService = .userInitiated
        delegateQueue.maxConcurrentOperationCount = 1
        session = URLSession(configuration: .default, delegate: self, delegateQueue: delegateQueue)
        let task = session.downloadTask(with: Self.remote.deletingLastPathComponent().appendingPathComponent(model.name))
        task.taskDescription = model.rawValue
        self.task = task
        task.resume()
    }

    func cancel() {
        task?.cancel()
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didWriteData: Int64, totalBytesWritten: Int64, totalBytesExpectedToWrite: Int64) {
        let p = Double(totalBytesWritten) / Double(max(1, totalBytesExpectedToWrite))
        Task { @MainActor in self.progress = p }
    }

    nonisolated func urlSession(_ session: URLSession, downloadTask: URLSessionDownloadTask,
                                didFinishDownloadingTo location: URL) {
        let model = OfflineModel(rawValue: downloadTask.taskDescription ?? "") ?? .turbo
        let staging = model.file.appendingPathExtension("download")
        do {
            guard let response = downloadTask.response as? HTTPURLResponse,
                  (200..<300).contains(response.statusCode) else {
                throw ModelDownloadError.invalidResponse
            }
            let fileManager = FileManager.default
            try? fileManager.removeItem(at: staging)
            try fileManager.moveItem(at: location, to: staging)
            try ModelFileValidator.validate(
                staging,
                expectedByteCount: model.bytes,
                expectedSHA256: model == .large ? Self.largeSHA256 : Self.expectedSHA256
            )
            try Self.install(staging, at: model.file)
            Task { @MainActor in
                self.downloading = false
                self.progress = 1
                self.task = nil
            }
        } catch {
            try? FileManager.default.removeItem(at: staging)
            Task { @MainActor in
                self.downloading = false
                self.error = error.localizedDescription
                self.task = nil
            }
        }
    }

    nonisolated func urlSession(_ session: URLSession, task: URLSessionTask, didCompleteWithError error: Error?) {
        if let error {
            let cancelled = (error as NSError).domain == NSURLErrorDomain
                && (error as NSError).code == NSURLErrorCancelled
            Task { @MainActor in
                self.downloading = false
                self.task = nil
                self.error = cancelled ? nil : "Could not download the model. Check your connection and try again."
            }
        }
    }

    nonisolated private static func install(_ staging: URL, at destination: URL) throws {
        let fileManager = FileManager.default
        if fileManager.fileExists(atPath: destination.path) {
            _ = try fileManager.replaceItemAt(destination, withItemAt: staging)
        } else {
            try fileManager.moveItem(at: staging, to: destination)
        }
    }
}

private enum ModelDownloadError: LocalizedError {
    case invalidResponse

    var errorDescription: String? {
        switch self {
        case .invalidResponse:
            return "The model server did not return a valid download. Try again later."
        }
    }
}
