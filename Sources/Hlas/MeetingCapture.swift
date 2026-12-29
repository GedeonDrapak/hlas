import AppKit
import AVFoundation
import ScreenCaptureKit

/// The two ScreenCaptureKit tracks share a presentation clock. Keep a
/// bounded reorder window, then commit finished mono blocks directly to AAC.
struct MeetingMixer {
    private static let rate = 16_000
    private var start: Double?
    private var base = 0
    private var pending = [Float]()
    private var cursor = [Int?](repeating: nil, count: 2)
    private var peakFrame = 0
    private(set) var received = [false, false]

    enum Failure: Error, LocalizedError {
        case discontinuity, audio, empty
        var errorDescription: String? {
            switch self {
            case .discontinuity: "Audio timing changed. Check the partial recording."
            case .audio: "The audio device stopped delivering usable samples."
            case .empty: "No sound was recorded. Check your input device and permissions."
            }
        }
    }

    mutating func add(_ samples: UnsafeBufferPointer<Float>, time: Double,
                      mic: Bool, write: (ArraySlice<Float>) throws -> Void) throws {
        guard time.isFinite, !samples.isEmpty, samples.count <= Self.rate * 2 else { throw Failure.audio }
        if start == nil { start = time }
        let delta = time - (start ?? time)
        guard delta.isFinite && abs(delta) < 86400 else { throw Failure.discontinuity }
        let track = mic ? 0 : 1
        var at = Int((delta * Double(Self.rate)).rounded())
        // Ignore small timestamp jitter introduced by each resampler.
        if let prior = cursor[track], abs(at - prior) < 160 { at = prior }
        guard at <= peakFrame + Self.rate * 4, at >= base - Self.rate else { throw Failure.discontinuity }
        let end = at + samples.count
        cursor[track] = end
        let skip = max(0, base - at)
        guard skip < samples.count else { return }
        received[track] = true
        if end - base > pending.count {
            pending.append(contentsOf: repeatElement(0, count: end - base - pending.count))
        }
        for i in skip..<samples.count {
            let index = at + i - base
            pending[index] = max(-1, min(1, pending[index] + samples[i] * 0.72))
        }
        peakFrame = max(peakFrame, end)
        // Quarter seconds, so the live transcript hears them soon.
        let ready = (pending.count - Self.rate) / 4000 * 4000
        if ready >= 4000 {
            for from in stride(from: 0, to: ready, by: 4000) { try write(pending[from..<(from + 4000)]) }
            pending.removeFirst(ready)
            base += ready
        }
    }

    mutating func finish(write: (ArraySlice<Float>) throws -> Void) throws {
        if !pending.isEmpty { try write(pending[...]); pending = [] }
        if !received[0] && !received[1] { throw Failure.empty }
    }
}

/// No screen output is registered. Both audio callbacks and finalization
/// are serialized, including on an OS-initiated stop.
final class MeetingCapture: NSObject, SCStreamOutput, SCStreamDelegate, AVCaptureAudioDataOutputSampleBufferDelegate, @unchecked Sendable {
    private let queue = DispatchQueue(label: "dev.hlas.meeting.audio", qos: .userInitiated)
    private var mic = CaptureResampler()
    private var system = CaptureResampler()
    private var mixer = MeetingMixer()
    private var file: AVAudioFile?
    private var pcm: AVAudioPCMBuffer?
    private var failure: Error?
    private var stream: SCStream?
    private var session: AVCaptureSession?
    private var sessionObservers: [NSObjectProtocol] = []
    private var ending = false
    private var pausedAt: Double?
    private var pausedDuration = 0.0

    func setPaused(_ value: Bool) {
        queue.sync {
            let now = ProcessInfo.processInfo.systemUptime
            if value && pausedAt == nil { pausedAt = now }
            if !value, let began = pausedAt {
                pausedDuration += now - began
                pausedAt = nil
                mic = CaptureResampler()
                system = CaptureResampler()
            }
        }
    }
    private let stopped: @Sendable (Error) -> Void
    /// Each mixed block after it is on disk. Runs on the capture queue, so it
    /// must only copy and return.
    private let audio: (@Sendable (ArraySlice<Float>) -> Void)?

    init(audio: (@Sendable (ArraySlice<Float>) -> Void)? = nil, stopped: @escaping @Sendable (Error) -> Void) {
        self.audio = audio
        self.stopped = stopped
    }

    /// One chosen microphone without the Mac audio.
    @MainActor func start(_ url: URL, only microphone: AVCaptureDevice) async throws {
        let session = AVCaptureSession()
        let input = try AVCaptureDeviceInput(device: microphone)
        let output = AVCaptureAudioDataOutput()
        guard session.canAddInput(input), session.canAddOutput(output) else { throw MeetingMixer.Failure.audio }
        session.addInput(input)
        session.addOutput(output)
        output.setSampleBufferDelegate(self, queue: queue)
        for (name, object) in [(AVCaptureSession.runtimeErrorNotification, session as AnyObject),
                               (AVCaptureDevice.wasDisconnectedNotification, microphone as AnyObject)] {
            sessionObservers.append(NotificationCenter.default.addObserver(forName: name, object: object, queue: nil) { [weak self] _ in
                guard let self else { return }
                self.queue.async { self.failed(MeetingMixer.Failure.audio) }
            })
        }
        try openFile(url)
        self.session = session
        // Starting a session blocks until the device runs.
        await withCheckedContinuation { done in
            DispatchQueue.global(qos: .userInitiated).async { session.startRunning(); done.resume() }
        }
        guard session.isRunning else {
            endSession()
            queue.sync { ending = true; file = nil }
            throw MeetingMixer.Failure.audio
        }
    }

    private func endSession() {
        sessionObservers.forEach(NotificationCenter.default.removeObserver)
        sessionObservers = []
        session?.stopRunning()
        session = nil
    }

    private func openFile(_ url: URL) throws {
        try queue.sync {
            let f = try AVAudioFile(forWriting: url, settings: [AVFormatIDKey: kAudioFormatMPEG4AAC,
                AVSampleRateKey: 16_000, AVNumberOfChannelsKey: 1, AVEncoderBitRateKey: 48_000])
            file = f
            pcm = AVAudioPCMBuffer(pcmFormat: f.processingFormat, frameCapacity: 100_000)
        }
    }

    /// `microphone` is the uniqueID of a chosen device, nil for the system one.
    @MainActor func start(_ url: URL, microphone: String?) async throws {
        let sources = try await SCShareableContent.excludingDesktopWindows(true, onScreenWindowsOnly: true)
        guard let display = sources.displays.first else { throw MeetingMixer.Failure.audio }
        let filter = SCContentFilter(display: display, excludingWindows: [])
        let config = SCStreamConfiguration()
        config.capturesAudio = true
        config.captureMicrophone = true
        config.microphoneCaptureDeviceID = microphone
        config.excludesCurrentProcessAudio = true
        config.channelCount = 1
        config.sampleRate = 48_000
        config.width = 16
        config.height = 16
        config.minimumFrameInterval = CMTime(seconds: 1, preferredTimescale: 60)
        let stream = SCStream(filter: filter, configuration: config, delegate: self)
        try stream.addStreamOutput(self, type: .audio, sampleHandlerQueue: queue)
        try stream.addStreamOutput(self, type: .microphone, sampleHandlerQueue: queue)
        try openFile(url)
        self.stream = stream
        do { try await stream.startCapture() }
        catch {
            self.stream = nil
            queue.sync { ending = true; file = nil }
            throw error
        }
    }

    func stream(_ stream: SCStream, didOutputSampleBuffer sample: CMSampleBuffer, of type: SCStreamOutputType) {
        guard type == .microphone || type == .audio else { return }
        take(sample, isMic: type == .microphone)
    }

    func captureOutput(_ output: AVCaptureOutput, didOutput sample: CMSampleBuffer, from connection: AVCaptureConnection) {
        take(sample, isMic: true)
    }

    private func take(_ sample: CMSampleBuffer, isMic: Bool) {
        guard !ending, pausedAt == nil, failure == nil, sample.isValid, sample.numSamples > 0 else { return }
        let buffer = isMic ? mic.convert(sample) : system.convert(sample)
        guard let buffer, let base = buffer.floatChannelData?[0] else { failed(MeetingMixer.Failure.audio); return }
        guard buffer.frameLength > 0 else { return }
        do {
            try mixer.add(UnsafeBufferPointer(start: base, count: Int(buffer.frameLength)),
                          time: sample.presentationTimeStamp.seconds - pausedDuration, mic: isMic, write: write)
        } catch { failed(error) }
    }

    private func write(_ samples: ArraySlice<Float>) throws {
        guard let file, let pcm, samples.count <= Int(pcm.frameCapacity),
              let dest = pcm.floatChannelData?[0] else { throw MeetingMixer.Failure.audio }
        pcm.frameLength = AVAudioFrameCount(samples.count)
        samples.withUnsafeBufferPointer { dest.update(from: $0.baseAddress!, count: samples.count) }
        try file.write(from: pcm)
        audio?(samples)
    }

    private func failed(_ error: Error) {
        guard !ending, failure == nil else { return }
        failure = error
        stopped(error)
    }

    func stream(_ stream: SCStream, didStopWithError error: Error) {
        queue.async { self.failed(error) }
    }

    @MainActor func stop() async throws -> Bool {
        queue.sync { ending = true }
        var stopError: Error?
        do { try await stream?.stopCapture() } catch { stopError = error }
        stream = nil
        let single = session != nil
        endSession()
        return try queue.sync {
            defer { file = nil; pcm = nil }
            try mixer.finish(write: write)
            if let error = failure ?? stopError { throw error }
            return single ? mixer.received[0] : mixer.received.allSatisfy { $0 }
        }
    }
}
