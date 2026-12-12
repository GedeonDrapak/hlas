import AVFoundation
import Foundation
import HlasCore
import Speech
import UIKit

/// Mono samples only, capped at one minute. No recording is written to disk.
final class Capture: @unchecked Sendable {
  private let lock = NSLock()
  private var samples = [Float]()
  let engine = AVAudioEngine()
  func start(onLimit: @escaping @Sendable () -> Void) throws {
    let session = AVAudioSession.sharedInstance()
    try session.setCategory(.record, mode: .measurement)
    try session.setActive(true)
    let input = engine.inputNode
    let format = input.outputFormat(forBus: 0)
    guard format.sampleRate > 0, format.channelCount > 0,
      let mono = AVAudioFormat(standardFormatWithSampleRate: 16_000, channels: 1),
      let converter = AVAudioConverter(from: format, to: mono)
    else { throw PhoneError("Mikrofon není dostupný.") }
    input.installTap(onBus: 0, bufferSize: 2048, format: format) { [weak self] pcm, _ in
      guard let self,
        let out = AVAudioPCMBuffer(
          pcmFormat: mono,
          frameCapacity: AVAudioFrameCount(
            ceil(Double(pcm.frameLength) * 16000 / format.sampleRate)) + 16)
      else { return }
      var consumed = false
      var error: NSError?
      converter.convert(to: out, error: &error) { _, flag in
        if consumed {
          flag.pointee = .noDataNow
          return nil
        }
        consumed = true
        flag.pointee = .haveData
        return pcm
      }
      guard error == nil, let data = out.floatChannelData?[0] else { return }
      let full = self.lock.withLock {
        let count = min(960_000 - self.samples.count, Int(out.frameLength))
        guard count > 0 else { return false }
        self.samples.append(contentsOf: UnsafeBufferPointer(start: data, count: count))
        return self.samples.count == 960_000
      }
      if full { onLimit() }
    }
    try engine.start()
  }
  func stop() -> [Float] {
    engine.stop()
    engine.inputNode.removeTap(onBus: 0)
    try? AVAudioSession.sharedInstance().setActive(false, options: .notifyOthersOnDeactivation)
    return lock.withLock { samples }
  }
}

struct PhoneError: LocalizedError {
  let errorDescription: String?
  init(_ text: String) { errorDescription = text }
}

@MainActor final class Dictation: ObservableObject {
  @Published var text = ""
  @Published var note = ""
  @Published var recording = false
  @Published var busy = false
  @Published var pending: [Float] = []
  private var capture: Capture?
  private var speech: SFSpeechRecognitionTask?
  private var task: Task<Void, Never>?
  private var expiry: Task<Void, Never>?
  private var session = UUID()

  func start() async {
    guard !busy, !recording, pending.isEmpty else { return }
    busy = true
    defer { busy = false }
    guard await AVAudioApplication.requestRecordPermission() else {
      note = "Povol mikrofon v Nastavení."
      return
    }
    guard UIApplication.shared.applicationState == .active else { return }
    let mic = Capture()
    do {
      try mic.start { [weak self] in Task { @MainActor in self?.stop() } }
      capture = mic
      recording = true
      note = "Poslouchám. Maximálně 60 sekund."
    } catch {
      _ = mic.stop()
      note = error.localizedDescription
    }
  }

  var onReady: (() -> Void)?
  func stop(keepForReview: Bool = false) {
    guard let mic = capture else { return }
    capture = nil
    recording = false
    pending = mic.stop()
    if pending.isEmpty {
      note = "Žádný zvuk. Zkus to znovu."
      return
    }
    expiry?.cancel()
    expiry = Task { [weak self] in
      do { try await Task.sleep(for: .seconds(300)) } catch { return }
      self?.discard()
    }
    if keepForReview { note = "Záznam zastaven. Vyber přepis nebo smazání." } else { onReady?() }
  }

  func discard() {
    session = UUID()
    speech?.cancel()
    speech = nil
    task?.cancel()
    task = nil
    expiry?.cancel()
    expiry = nil
    pending = []
    busy = false
    note = ""
  }
  func transcribe(mode: String, language: String, preferred: [String], words: String) {
    guard !busy, !pending.isEmpty else { return }
    let id = UUID()
    session = id
    busy = true
    note = "Přepisuju…"
    if mode == "local" {
      SFSpeechRecognizer.requestAuthorization { [weak self] auth in
        Task { @MainActor in
          guard let self, self.session == id else { return }
          guard auth == .authorized,
            let recognizer = SFSpeechRecognizer(locale: Locale(identifier: language)),
            recognizer.supportsOnDeviceRecognition,
            let format = AVAudioFormat(standardFormatWithSampleRate: 16000, channels: 1),
            let pcm = AVAudioPCMBuffer(
              pcmFormat: format, frameCapacity: AVAudioFrameCount(self.pending.count))
          else {
            self.fail(
              "Pro tento jazyk není dostupný lokální přepis. Zkontroluj oprávnění nebo vyber jiný režim."
            )
            return
          }
          pcm.frameLength = pcm.frameCapacity
          self.pending.withUnsafeBufferPointer {
            pcm.floatChannelData![0].update(from: $0.baseAddress!, count: $0.count)
          }
          let request = SFSpeechAudioBufferRecognitionRequest()
          request.requiresOnDeviceRecognition = true
          request.shouldReportPartialResults = false
          request.contextualStrings = Array(WordList.merged([], with: words).prefix(100))
          self.speech = recognizer.recognitionTask(with: request) { [weak self] result, error in
            Task { @MainActor in
              guard let self, self.session == id else { return }
              if let result, result.isFinal {
                self.finish(result.bestTranscription.formattedString)
              } else if error != nil {
                self.fail("Lokální přepis se nezdařil.")
              }
            }
          }
          request.append(pcm)
          request.endAudio()
        }
      }
      return
    }
    let engine: Transcriber
    guard let key = KeychainStore.string(for: mode), !key.isEmpty else {
      fail("Doplň klíč v nastavení.")
      return
    }
    if mode == "gemini" {
      engine = GeminiTranscriber(apiKey: key)
    } else {
      engine = OpenAICompatibleTranscriber(
        endpoint: HlasCloud.transcriptionEndpoint, apiKey: key, model: "hlas-cloud",
        providerName: "Hlas Cloud")
    }
    task = Task {
      do {
        guard let audio = AudioPreparation.padded(pending) else {
          fail("Neslyším řeč.")
          return
        }
        let prompt = WordList.merged([], with: words).joined(separator: ", ")
        let value = try await engine.transcribe(
          samples: audio, language: PreferredLanguages(preferred).singleHint, prompt: prompt,
          keepAlive: 0)
        guard session == id else { return }
        finish(value)
      } catch { if session == id { fail(error.localizedDescription) } }
    }
  }
  private func fail(_ why: String) {
    busy = false
    note = why
  }
  private func finish(_ value: String) {
    let output = Hallucinations.filter(value)
    guard !output.isEmpty else {
      fail("Nepodařilo se rozpoznat řeč.")
      return
    }
    text = output
    discard()
  }
}
