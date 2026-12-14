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
