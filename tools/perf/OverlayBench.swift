import AppKit
import Darwin
import Foundation
import HlasCore
import QuartzCore

/// Injected into a disposable checkout by run-mac.sh. Never in the shipped app.
/// A display-link callback measures scheduling, not photons reaching the panel.
@MainActor final class OverlayBench: NSObject {
    private let overlay: OverlayPanel
    private var ticks = [Double]()
    private var link: CADisplayLink?
    private static var bodies = 0

    init(_ overlay: OverlayPanel) { self.overlay = overlay }
    static func countBody() { bodies += 1 }

    private func memory() -> [String: Double] {
        var info = task_vm_info_data_t()
        var size = mach_msg_type_number_t(MemoryLayout.size(ofValue: info) / MemoryLayout<integer_t>.size)
        let result = withUnsafeMutablePointer(to: &info) {
            $0.withMemoryRebound(to: integer_t.self, capacity: Int(size)) {
                task_info(mach_task_self_, task_flavor_t(TASK_VM_INFO), $0, &size)
            }
        }
        guard result == KERN_SUCCESS else { return [:] }
        let m = 1048576.0
        return ["rssMiB": Double(info.resident_size)/m, "physMiB": Double(info.phys_footprint)/m,
                "peakRSSMiB": Double(info.resident_size_peak)/m]
    }

    private func cpu() -> Double {
        var r = rusage()
        getrusage(RUSAGE_SELF, &r)
        return Double(r.ru_utime.tv_sec + r.ru_stime.tv_sec)
            + Double(r.ru_utime.tv_usec + r.ru_stime.tv_usec)/1_000_000
    }

    private func report(_ label: String, _ values: [String: Double] = [:]) {
        let v = memory().merging(values) { _, rhs in rhs }
        var result: [String: Any] = v.mapValues { ($0 * 1000).rounded() / 1000 }
        result["stage"] = label
        if let data = try? JSONSerialization.data(withJSONObject: result, options: [.sortedKeys]) {
            FileHandle.standardOutput.write(data + Data([10]))
        }
    }

    @objc private func frame(_ sender: CADisplayLink) {
        ticks.append(CACurrentMediaTime())
    }

    private func idle(_ label: String, seconds: Double) async {
        let c = cpu(), t = CACurrentMediaTime()
        try? await Task.sleep(for: .seconds(seconds))
        report(label, ["cpuPct": (cpu()-c) * 100 / (CACurrentMediaTime()-t)])
    }

    private func animate(_ label: String, state: OverlayState, seconds: Double) async {
        let t = CACurrentMediaTime()
        overlay.show(state)
        let show = (CACurrentMediaTime()-t)*1000
        let screen = NSScreen.main!
        let display = screen.displayLink(target: self, selector: #selector(frame(_:)))
        self.link = display
        let hz = Float(max(screen.maximumFramesPerSecond, 60))
        display.preferredFrameRateRange = CAFrameRateRange(minimum: 30, maximum: hz, preferred: hz)
        display.add(to: .main, forMode: .common)
        try? await Task.sleep(for: .milliseconds(500))
        let first = ticks.first.map { ($0-t)*1000 } ?? 0
        ticks.removeAll(keepingCapacity: true)
        Self.bodies = 0
        let start = CACurrentMediaTime(), c = cpu()
        var n = 0
        while CACurrentMediaTime()-start < seconds {
            if state == .recording {
                let phase = Float(n)*0.35
                let level = 0.13 + 0.75 * abs(sin(phase) * sin(phase * 0.43))
                overlay.model.push(level: level)
                overlay.model.elapsed = Double(n) / 20
            }
            n += 1
            let wait = max(0.001, start + Double(n)*0.05 - CACurrentMediaTime())
            try? await Task.sleep(for: .seconds(wait))
        }
        let elapsed = CACurrentMediaTime()-start
        let usage = (cpu()-c)*100/elapsed
        display.invalidate()
        link = nil
        let intervals = zip(ticks.dropFirst(), ticks).map { ($0 - $1) * 1000 }.sorted()
        func percentile(_ p: Double) -> Double {
            if intervals.isEmpty { return 0 }
            return intervals[Int(Double(intervals.count-1)*p)]
        }
        var result = ["showMS":show, "cpuPct":usage, "callbacksPerSec":Double(ticks.count)/elapsed,
                      "bodyCalls":Double(Self.bodies), "elapsed":elapsed]
        if !intervals.isEmpty {
            result["firstLinkMS"] = first
            result["medianMS"] = percentile(0.5)
            result["p95MS"] = percentile(0.95)
            result["p99MS"] = percentile(0.99)
            result["maxMS"] = intervals.last
            result["over33MS"] = Double(intervals.filter { $0 > 33.34 }.count)
        }
        report(label, result)
        ticks.removeAll(keepingCapacity: true)
    }

    /// Render only the test panel into a bitmap. This is a main-thread
    /// stress test at fixed deadlines, not a physical frame-rate reading.
    private func render(_ state: OverlayState, label: String) async throws {
        overlay.show(state)
        try await Task.sleep(for: .milliseconds(500))
        guard let view = overlay.panel?.contentView,
              let rep = view.bitmapImageRepForCachingDisplay(in: view.bounds)
        else { throw CocoaError(.fileWriteUnknown) }
        let fps = 120
        let frames = Int(ProcessInfo.processInfo.environment["HLAS_RENDER_FRAMES"] ?? "") ?? 720
        var costs: [Double] = [], delays: [Double] = []
        let start = ContinuousClock.now
        var over = 0
        for n in 0..<frames {
            let time = start.advanced(by: .seconds(Double(n) / Double(fps)))
            try await Task.sleep(until: time, tolerance: .microseconds(100), clock: .continuous)
            let began = CACurrentMediaTime()
            let delta = time.duration(to: .now).components
            let lag = Double(delta.seconds) * 1000 + Double(delta.attoseconds) / 1e15
            if state == .recording && n.isMultiple(of: 6) {
                overlay.model.push(level: 0.1 + 0.8 * abs(sin(Float(n) / 17) * cos(Float(n) / 81)))
                overlay.model.elapsed = Double(n) / Double(fps)
            }
            autoreleasepool {
                view.layoutSubtreeIfNeeded()
                view.displayIfNeeded()
                CATransaction.flush()
                view.cacheDisplay(in: view.bounds, to: rep)
            }
            let cost = (CACurrentMediaTime()-began) * 1000
            if lag + cost > 1000 / Double(fps) { over += 1 }
            costs.append(cost)
            delays.append(lag)
        }
        costs.sort()
        delays.sort()
        guard !costs.isEmpty else { throw CocoaError(.fileReadCorruptFile) }
        report(label, ["frames": Double(frames), "missedDeadlines": Double(over),
                       "drawMedianMS": costs[frames/2], "drawP95MS": costs[frames*95/100],
                       "drawP99MS": costs[frames*99/100], "drawMaxMS": costs[frames-1],
                       "wakeP95MS": delays[frames*95/100]])
        try rep.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: label + ".png"))
    }

    /// Three independent series of short takes, followed by the real
    /// three-minute idle timeout. No accelerated clock or explicit unload.
    private func soak() async throws {
        guard let path = ProcessInfo.processInfo.environment["HLAS_CZECH_FIXTURE"] else {
            throw CocoaError(.fileNoSuchFile)
        }
        let pcm = try AudioFileImporter.read(URL(fileURLWithPath: path), token: CancellationToken())
        guard let audio = AudioPreparation.padded(pcm) else { throw CocoaError(.fileReadCorruptFile) }
        let engine = LocalWhisper()
        defer { engine.unloadAndWait() }
        let preferred = PreferredWhisper(codes: ["cs", "en"], engine: engine)
        var reference: String?
        for cycle in 1...3 {
            for take in 1...24 {
                engine.prepare(keepAlive: 180)
                overlay.model.elapsed = 0
                await animate("capture", state: .recording, seconds: 4)
                overlay.show(.transcribing)
                let start = CACurrentMediaTime()
                let result = try await preferred.transcribe(samples: audio, language: nil, prompt: nil, keepAlive: 180)
                let ms = (CACurrentMediaTime() - start) * 1000
                overlay.hide()
                guard result.localizedLowercase.contains("nabídku petrovi"), reference == nil || result == reference
                    else { throw CocoaError(.fileReadCorruptFile) }
                reference = result
                report("take", ["cycle": Double(cycle), "number": Double(take), "ms": ms])
                try await Task.sleep(for: .seconds(1))
            }
            await idle("warm", seconds: 165)
            await idle("afterTimer", seconds: 25)
            await idle("settled", seconds: 30)
        }
    }

    private func speech() async throws {
        let env = ProcessInfo.processInfo.environment
        guard let path = env["HLAS_CZECH_FIXTURE"] else { return }
        let file = URL(fileURLWithPath: path)
        let pcm = try AudioFileImporter.read(file, token: CancellationToken())
        guard let speech = AudioPreparation.padded(pcm) else { throw CocoaError(.fileReadCorruptFile) }
        let local = LocalWhisper()
        defer { local.unloadAndWait() }
        let mixed = PreferredWhisper(codes: ["cs", "en"], engine: local)
        let count = Int(env["HLAS_STT_ROUNDS"] ?? "") ?? 5
        for n in 0...count*2 {
            let time = CACurrentMediaTime()
            let auto = n > count
            let value = try await mixed.transcribe(samples: speech, language: auto ? nil : "cs", prompt: nil, keepAlive: 180)
            let ms = (CACurrentMediaTime()-time)*1000
            let matches = value.localizedLowercase.contains("nabídku petrovi") && value.localizedLowercase.contains("v češtině")
            report(n == 0 ? "cold" : auto ? "preferred" : "fixed", ["ms":ms, "wordsOK":matches ? 1:0, "chars":Double(value.count)])
        }
        local.unloadAndWait()
        await idle("afterUnload", seconds: 3)
    }

    private func captureMeetings() async throws {
        let model = MacMeetings.shared
        for page in MacMeetings.Page.allCases {
            model.show(page)
            try await Task.sleep(for: .seconds(1))
            guard let window = NSApp.windows.first(where: { $0.title == "Hlas · Meetings" }),
                  let view = window.contentView?.superview,
                  let bitmap = view.bitmapImageRepForCachingDisplay(in: view.bounds)
                  else { throw CocoaError(.fileNoSuchFile) }
            view.cacheDisplay(in: view.bounds, to: bitmap)
            try bitmap.representation(using: .png, properties: [:])?.write(to: URL(fileURLWithPath: page.rawValue + ".png"))
        }
    }

    func run() async {
        let env = ProcessInfo.processInfo.environment
        let mode = env["HLAS_BENCH_MODE"] ?? "all"
        let start = Double(env["HLAS_BENCH_START"] ?? "") ?? Date().timeIntervalSince1970
        report("launch", ["launchMS":(Date().timeIntervalSince1970-start)*1000,
                          "refresh": Double(NSScreen.main?.maximumFramesPerSecond ?? 0),
                          "reduceMotion":NSWorkspace.shared.accessibilityDisplayShouldReduceMotion ? 1:0])
        do {
            await idle("idle", seconds: 5)
            if mode == "meetings" { try await captureMeetings() }
            if mode == "soak" { try await soak() }
            if mode == "render" {
                try await render(.recording, label: "meter")
                try await render(.transcribing, label: "processing")
                overlay.hide()
            }
            if mode == "all" || mode == "ui" {
                let duration = Double(env["HLAS_BENCH_SECONDS"] ?? "") ?? 8
                for _ in 0..<(Int(env["HLAS_BENCH_ROUNDS"] ?? "") ?? 2) {
                    await animate("recording", state: .recording, seconds: duration)
                    await animate("transcribing", state: .transcribing, seconds: duration)
                    overlay.hide()
                    await idle("hidden", seconds: 4)
                }
            }
            if mode == "all" || mode == "stt" { try await speech() }
            await idle("end", seconds: Double(env["HLAS_BENCH_IDLE"] ?? "") ?? 2)
            exit(0)
        } catch {
            report("error", ["code":Double((error as NSError).code)])
            exit(1)
        }
    }
}
