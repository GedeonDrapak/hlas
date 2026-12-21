import AppIntents
import SwiftUI
import WidgetKit
#if os(iOS)
import ActivityKit
#endif

private let mint = Color(hue: 153 / 360, saturation: 1, brightness: 0.90)
private let ink = Color(white: 0.08)
private let paper = Color(white: 0.95)
private let widgetName = "HlasShortcuts"
#if os(iOS)
private let route = "hlasphone://"
private let startPage = "recordings"
#else
private let route = "hlas://"
private let startPage = "meetings"
#endif

struct SwitchActions: AppIntent {
    static var title: LocalizedStringResource = "Hlas"
    static var isDiscoverable: Bool { false }
    func perform() async throws -> some IntentResult {
        let defaults = UserDefaults.standard
        defaults.set(!defaults.bool(forKey: "moreActions"), forKey: "moreActions")
        WidgetCenter.shared.reloadTimelines(ofKind: widgetName)
        return .result()
    }
}

private struct Entry: TimelineEntry {
    let date = Date()
    let more: Bool
}

private struct Provider: TimelineProvider {
    func placeholder(in context: Context) -> Entry { Entry(more: false) }
    func getSnapshot(in context: Context, completion: @escaping (Entry) -> Void) {
        completion(Entry(more: UserDefaults.standard.bool(forKey: "moreActions")))
    }
    func getTimeline(in context: Context, completion: @escaping (Timeline<Entry>) -> Void) {
        getSnapshot(in: context) { completion(Timeline(entries: [$0], policy: .never)) }
    }
}

private struct Actions: View {
    let entry: Entry
    @Environment(\.widgetFamily) private var family

    @Environment(\.accessibilityReduceTransparency) private var solid
    @Environment(\.widgetRenderingMode) private var rendering
    @Environment(\.showsWidgetContainerBackground) private var backgroundVisible
    private var natural: Bool { rendering == .fullColor && backgroundVisible }

    private func action(_ label: String, _ symbol: String, _ path: String, compact: Bool = false) -> some View {
        Link(destination: URL(string: route + path)!) {
            VStack(spacing: 7) {
                Image(systemName: symbol).font(.title3).foregroundStyle(natural ? mint : Color.primary).widgetAccentable()
                Text(label).font(.caption.weight(.medium)).lineLimit(1).minimumScaleFactor(0.7)
            }
            .frame(maxWidth: .infinity, minHeight: compact ? 58 : 68)
            .background(Color.primary.opacity(solid ? 0.13 : 0.055), in: RoundedRectangle(cornerRadius: 16))
        }
    }

    var body: some View {
        VStack(spacing: 8) {
            HStack {
                if family != .systemSmall {
                    Label("HLAS", systemImage: "waveform").font(.caption.bold()).tracking(2)
                }
                Spacer()
                Button(intent: SwitchActions()) {
                    Image(systemName: entry.more ? "chevron.left" : "ellipsis")
                        .frame(width: 33, height: 30).background(Color.primary.opacity(0.075), in: Capsule())
                }.buttonStyle(.plain).accessibilityLabel(entry.more ? "Back" : "More")
            }
            HStack(spacing: 7) {
                #if os(iOS)
                if entry.more { action("Přehled", "chart.bar", "stats") }
                else { action("Schůzky", "waveform", "recordings") }
                if family == .systemMedium {
                    action("Zápisy", "folder", "library")
                    if entry.more { action("Schůzky", "waveform", "recordings") }
                    else { action("Klávesnice", "keyboard", "keyboard") }
                }
                #else
                if entry.more { action("Overview", "chart.bar", "stats") }
                else {
                    Button(intent: StartMeetingIntent()) {
                        VStack(spacing: 7) {
                            Image(systemName: "record.circle").font(.title2).widgetAccentable()
                            Text("Start meeting").font(.caption.weight(.semibold)).lineLimit(1).minimumScaleFactor(0.7)
                        }
                        .frame(maxWidth: .infinity, minHeight: 68)
                        .foregroundStyle(natural ? mint : Color.primary)
                        .background(Color.primary.opacity(0.07), in: RoundedRectangle(cornerRadius: 16))
                    }.buttonStyle(.plain).accessibilityLabel("Start meeting recording")
                }
                if family == .systemMedium {
                    if entry.more { action("Meetings", "waveform", "meetings") }
                    else { action("Notes", "folder", "notes") }
                    if entry.more { action("Settings", "slider.horizontal.3", "settings") }
                    else { action("History", "clock", "history") }
                }
                #endif
            }
        }
        .foregroundStyle(natural ? paper : Color.primary)
        .widgetURL(URL(string: route + (entry.more ? "stats" : startPage)))
        .containerBackground(for: .widget) {
            ZStack {
                if solid { ink } else { Rectangle().fill(.ultraThinMaterial).environment(\.colorScheme, .dark) }
                #if os(iOS)
                LinearGradient(colors: [mint.opacity(0.09), ink.opacity(0.16), mint.opacity(0.025)],
                               startPoint: .topLeading, endPoint: .bottomTrailing)
                #endif
            }
        }
    }
}

struct HlasActions: Widget {
    var body: some WidgetConfiguration {
        StaticConfiguration(kind: widgetName, provider: Provider()) { entry in Actions(entry: entry) }
            .containerBackgroundRemovable(true)
            .configurationDisplayName("Hlas")
            .description("Hlas · Meetings")
            .supportedFamilies([.systemSmall, .systemMedium])
    }
}

#if os(iOS)
private struct RecordingLive: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: SessionActivity.self) { context in
            HStack(spacing: 14) {
                Image(systemName: "waveform").font(.largeTitle).foregroundStyle(mint)
                VStack(alignment: .leading) {
                    Text("Hlas nahrává").font(.headline)
                    Text(context.state.since, style: .timer).monospacedDigit()
                }
                Spacer()
                Button(intent: StopSession(context.attributes.id)) {
                    Label("Uložit", systemImage: "stop.fill")
                }.tint(mint).foregroundStyle(ink).buttonStyle(.borderedProminent)
            }
            .padding(18).foregroundStyle(paper).activityBackgroundTint(ink)
            .widgetURL(URL(string: "hlasphone://recordings"))
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Label("Hlas", systemImage: "waveform").foregroundStyle(mint)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    Text(context.state.since, style: .timer).monospacedDigit().frame(width: 87)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    Button(intent: StopSession(context.attributes.id)) {
                        Label("Zastavit a uložit", systemImage: "stop.fill")
                    }.tint(mint)
                }
            } compactLeading: {
                Image(systemName: "waveform").foregroundStyle(mint)
            } compactTrailing: {
                Text(context.state.since, style: .timer).monospacedDigit().font(.caption).frame(width: 57)
            } minimal: {
                Image(systemName: "waveform").foregroundStyle(mint)
            }
            .widgetURL(URL(string: "hlasphone://recordings"))
        }
    }
}
#endif

@main struct HlasWidgets: WidgetBundle {
    var body: some Widget {
        HlasActions()
        #if os(iOS)
        RecordingLive()
        #endif
    }
}
