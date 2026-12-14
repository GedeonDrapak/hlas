import AVFoundation
import Foundation
import HlasCore
import Speech

extension PhonePreferences {
    @MainActor func engineForTranscription() async throws -> Transcriber {
        if mode == .local {
            if SFSpeechRecognizer.authorizationStatus() == .notDetermined {
                _ = await withCheckedContinuation { result in
                    SFSpeechRecognizer.requestAuthorization { result.resume(returning: $0) }
                }
            }
            guard SFSpeechRecognizer.authorizationStatus() == .authorized else {
                throw PhoneError("Povol rozpoznávání řeči v nastavení iPhonu.")
            }
            if #available(iOS 26, *), let locale = await InstalledSpeech.available(language) {
                return InstalledSpeech(locale: locale, words: words)
            }
            return try AppleSpeech(locale: language, words: words)
        }
        guard let key = KeychainStore.string(for: mode.rawValue), !key.isEmpty else {
            throw PhoneError("Chybí klíč pro " + mode.name + ". Doplň ho v nastavení.")
        }
        return try mode.transcriber(key: key, preferred: preferred.codes)
    }
}

/// One bounded recognition at a time. The OS may send a late result after
/// cancellation, so each continuation belongs to exactly one operation.
@MainActor final class AppleSpeech: Transcriber {
    private let recognizer: SFSpeechRecognizer
    private let words: [String]
    private var operation = UUID()
    private var waiter: CheckedContinuation<String, Error>?
    private var recognition: SFSpeechRecognitionTask?
    private var timer: Task<Void, Never>?

    init(locale: String, words: [String]) throws {
        guard let recognizer = SFSpeechRecognizer(locale: Locale(identifier: locale)),
              recognizer.supportsOnDeviceRecognition else {
            throw PhoneError("Tento jazyk nemá v telefonu offline přepis. Zkus jiný jazyk nebo vlastní API klíč.")
        }
        self.recognizer = recognizer
        self.words = words
    }

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        try Task.checkCancellation()
        guard waiter == nil, !samples.isEmpty, samples.count <= 61 * 16_000,
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
            let pcm = AVAudioPCMBuffer(pcmFormat: format, frameCapacity: AVAudioFrameCount(samples.count)),
            let dest = pcm.floatChannelData?[0] else { throw PhoneError("Zvuk se nepodařilo načíst.") }
        pcm.frameLength = pcm.frameCapacity
        samples.withUnsafeBufferPointer { dest.update(from: $0.baseAddress!, count: $0.count) }
        let id = UUID()
        operation = id
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                waiter = continuation
                let request = SFSpeechAudioBufferRecognitionRequest()
                request.requiresOnDeviceRecognition = true
                request.shouldReportPartialResults = false
                request.contextualStrings = words
                recognition = recognizer.recognitionTask(with: request) { [weak self] result, error in
                    Task { @MainActor in
                        guard let self, self.operation == id else { return }
                        if let result, result.isFinal {
                            self.resolve(.success(result.bestTranscription.formattedString))
                        } else if error != nil {
                            self.resolve(.failure(PhoneError("Místní přepis se nezdařil.")))
                        }
                    }
                }
                request.append(pcm)
                request.endAudio()
                timer = Task { [weak self] in
                    do { try await Task.sleep(for: .seconds(85)) } catch { return }
                    guard let self, self.operation == id else { return }
                    self.resolve(.failure(PhoneError("Přepis trvá dlouho. Zkus to znovu.")))
                }
            }
        } onCancel: { [weak self] in
            Task { @MainActor in
                guard let self, self.operation == id else { return }
                self.resolve(.failure(CancellationError()))
            }
        }
    }

    private func resolve(_ result: Result<String, Error>) {
        operation = UUID()
        timer?.cancel()
        timer = nil
        if case .failure = result { recognition?.cancel() }
        recognition = nil
        waiter?.resume(with: result)
        waiter = nil
    }
}

/// Resolve exact device capabilities at runtime. Never start a model
/// download or switch to a remote provider on an unsupported phone.
@available(iOS 26, *)
struct InstalledSpeech: Transcriber {
    let locale: Locale
    let words: [String]

    static func available(_ code: String) async -> Locale? {
        guard SpeechTranscriber.isAvailable,
              let equivalent = await SpeechTranscriber.supportedLocale(equivalentTo: Locale(identifier: code)),
              await SpeechTranscriber.installedLocales.contains(where: {
                  $0.identifier(.bcp47) == equivalent.identifier(.bcp47)
              }) else { return nil }
        return equivalent
    }

    private func analyze(_ samples: [Float]) async throws -> String {
        try Task.checkCancellation()
        let module = SpeechTranscriber(locale: locale, preset: .transcription)
        guard !samples.isEmpty, samples.count <= 61 * 16_000,
              let natural = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
              let input = AVAudioPCMBuffer(pcmFormat: natural, frameCapacity: AVAudioFrameCount(samples.count)),
              let destination = input.floatChannelData?[0],
              let best = await SpeechAnalyzer.bestAvailableAudioFormat(compatibleWith: [module], considering: natural)
        else { throw PhoneError("Chybí místní zvukový formát.") }
        samples.withUnsafeBufferPointer { destination.update(from: $0.baseAddress!, count: samples.count) }
        input.frameLength = input.frameCapacity
        let buffer: AVAudioPCMBuffer
        if best == natural { buffer = input }
        else {
            let count = AVAudioFrameCount(ceil(Double(samples.count) * best.sampleRate / 16_000)) + 128
            guard let converter = AVAudioConverter(from: natural, to: best),
                  let converted = AVAudioPCMBuffer(pcmFormat: best, frameCapacity: count)
            else { throw PhoneError("Nelze převést zvuk.") }
            var consumed = false
            var error: NSError?
            let status = converter.convert(to: converted, error: &error) { _, flag in
                if consumed { flag.pointee = .endOfStream; return nil }
                consumed = true
                flag.pointee = .haveData
                return input
            }
            guard status != .error, error == nil, converted.frameLength > 0 else { throw PhoneError("Nelze převést zvuk.") }
            buffer = converted
        }
        let analyzer = SpeechAnalyzer(modules: [module])
        if !words.isEmpty {
            let context = AnalysisContext()
            context.contextualStrings[.general] = words
            try await analyzer.setContext(context)
        }
        let result = Task {
            var text = ""
            for try await part in module.results where part.isFinal {
                text += String(part.text.characters)
            }
            return text.trimmingCharacters(in: .whitespacesAndNewlines)
        }
        return try await withTaskCancellationHandler {
            do {
                let input = AsyncStream<AnalyzerInput>.makeStream()
                input.continuation.yield(AnalyzerInput(buffer: buffer))
                input.continuation.finish()
                try await analyzer.start(inputSequence: input.stream)
                try await analyzer.finalizeAndFinishThroughEndOfInput()
                try Task.checkCancellation()
                let value = try await result.value
                guard !value.isEmpty else { throw PhoneError("Nerozpoznal jsem řeč.") }
                return value
            } catch {
                result.cancel()
                await analyzer.cancelAndFinishNow()
                throw error
            }
        } onCancel: {
            result.cancel()
            Task { await analyzer.cancelAndFinishNow() }
        }
    }

    func transcribe(samples: [Float], language: String?, prompt: String?, keepAlive: Double) async throws -> String {
        do { return try await analyze(samples) }
        catch {
            try Task.checkCancellation()
            return try await AppleSpeech(locale: locale.identifier, words: words)
                .transcribe(samples: samples, language: language, prompt: prompt, keepAlive: keepAlive)
        }
    }
}
