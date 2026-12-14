import AppKit
import SwiftUI

struct ReleaseHighlights: Decodable {
    struct Highlight: Decodable {
        let symbol: String
        let title: String
        let detail: String
    }
    let version: String
    let build: String
    let highlights: [Highlight]

    static func bundled(in bundle: Bundle = .main) -> Self? {
        guard let url = bundle.url(forResource: "WhatsNew", withExtension: "json"),
              let data = try? Data(contentsOf: url),
              let notes = try? JSONDecoder().decode(Self.self, from: data),
              notes.version == bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String,
              notes.build == bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
              (1...3).contains(notes.highlights.count) else { return nil }
        return notes
    }

    private static let key = "lastPresentedRelease"
    func pending(in defaults: UserDefaults) -> Bool {
        guard let seen = defaults.stringArray(forKey: Self.key), seen.count == 2 else { return true }
        let order = version.compare(seen[0], options: .numeric)
        return order == .orderedDescending ||
            (order == .orderedSame && build.compare(seen[1], options: .numeric) == .orderedDescending)
    }

    func markSeen(in defaults: UserDefaults) {
        if pending(in: defaults) { defaults.set([version, build], forKey: Self.key) }
    }

    func shouldAnnounce(in defaults: UserDefaults) -> Bool {
        // First installs get the welcome tour. Existing installations from
        // before this feature have hasOnboarded but no version marker.
        guard defaults.bool(forKey: "hasOnboarded") else {
            markSeen(in: defaults)
            return false
        }
        return pending(in: defaults)
    }
}

@MainActor final class WhatsNewWindow: NSObject, NSWindowDelegate {
    static let shared = WhatsNewWindow()
    private var window: NSPanel?
    private var scheduled: Task<Void, Never>?

    func schedule(_ notes: ReleaseHighlights, whenReady: @escaping @MainActor () -> Bool) {
        guard notes.shouldAnnounce(in: .standard) else { return }
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            do {
                try await Task.sleep(for: .seconds(1))
                // Never poll indefinitely during a meeting. If launch stays
                // busy the notice remains pending for the next launch.
                for _ in 0..<12 {
                    guard notes.pending(in: .standard), !Task.isCancelled else { return }
                    if whenReady(), NSApp.modalWindow == nil, CGDisplayIsAsleep(CGMainDisplayID()) == 0 {
                        self?.show(notes, automatic: true)
                        return
                    }
                    try await Task.sleep(for: .seconds(5))
                }
            } catch { return }
        }
    }

    func show(_ notes: ReleaseHighlights, automatic: Bool = false) {
        scheduled?.cancel()
        scheduled = nil
        if window == nil {
            let panel = NSPanel(contentRect: .zero, styleMask: [.titled, .closable, .fullSizeContentView, .nonactivatingPanel],
                                backing: .buffered, defer: false)
            panel.title = "What’s new in Hlas"
            panel.titleVisibility = .hidden
            panel.titlebarAppearsTransparent = true
            panel.backgroundColor = NSColor(DS.bg)
            panel.isMovableByWindowBackground = true
            panel.hidesOnDeactivate = false
            panel.isReleasedWhenClosed = false
            panel.appearance = NSAppearance(named: .darkAqua)
            panel.delegate = self
            let host = NSHostingView(rootView: ReleaseView(notes: notes) { [weak panel] in panel?.close() })
            panel.contentView = host
            let size = host.fittingSize
            panel.setFrame(NSRect(origin: .zero, size: size), display: false)
            panel.center()
            window = panel
        }
        if automatic {
            window?.orderFrontRegardless()
        } else {
            NSApp.activate(ignoringOtherApps: true)
            window?.makeKeyAndOrderFront(nil)
        }
        if window?.isVisible == true { notes.markSeen(in: .standard) }
    }

    func windowWillClose(_ notification: Notification) { window = nil }
}

private struct ReleaseView: View {
    let notes: ReleaseHighlights
    let close: () -> Void
    @Environment(\.accessibilityReduceMotion) private var reduced
    @State private var entered = false

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {
            HStack(spacing: 8) {
                HlasMark().fill(DS.brand).frame(width: 17, height: 23)
                Text("HLAS").font(DS.display(19)).tracking(3)
                Spacer()
                Text("v" + notes.version).font(DS.label(12)).foregroundStyle(DS.brand)
                    .padding(.horizontal, 10).padding(.vertical, 5)
                    .background(DS.brand.opacity(0.10), in: Capsule())
            }
            Text("What’s new").font(DS.text(33, weight: .bold)).padding(.top, 18)
                .accessibilityAddTraits(.isHeader)
            ForEach(notes.highlights.indices, id: \.self) { i in
                let item = notes.highlights[i]
                HStack(alignment: .top, spacing: 15) {
                    Image(systemName: item.symbol).font(.system(size: 18, weight: .medium))
                        .foregroundStyle(DS.brand).frame(width: 38, height: 38)
                        .background(DS.brand.opacity(0.09), in: RoundedRectangle(cornerRadius: 12))
                        .accessibilityHidden(true)
                    VStack(alignment: .leading, spacing: 5) {
                        Text(item.title).font(DS.text(16, weight: .bold))
                        Text(item.detail).font(DS.text(14)).foregroundStyle(Color(white: 0.73))
                            .lineSpacing(2).fixedSize(horizontal: false, vertical: true)
                    }
                }
                .padding(.vertical, 16)
                .opacity(entered || reduced ? 1 : 0)
                .offset(y: entered || reduced ? 0 : 6)
                .animation(reduced ? nil : .smooth(duration: 0.28).delay(Double(i)*0.055), value: entered)
                if i < notes.highlights.count - 1 { Divider().padding(.leading, 53) }
            }
            Button(action: close) {
                Text("Got it").font(DS.text(15, weight: .bold)).foregroundStyle(DS.bg)
                    .frame(maxWidth: .infinity, minHeight: 44)
                    .background(DS.brand, in: RoundedRectangle(cornerRadius: 13))
            }.buttonStyle(.plain).keyboardShortcut(.defaultAction).padding(.top, 10)
        }
        .foregroundStyle(DS.fg)
        .padding(.horizontal, 30).padding(.top, 42).padding(.bottom, 26)
        .frame(width: 470).fixedSize(horizontal: false, vertical: true)
        .background {
            DS.bg.overlay(RadialGradient(colors: [DS.brand.opacity(0.17), .clear],
                                         center: .topTrailing, startRadius: 0, endRadius: 310))
        }
        .ignoresSafeArea()
        .onAppear { entered = true }
        .onExitCommand(perform: close)
    }
}
