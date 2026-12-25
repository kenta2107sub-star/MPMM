import WidgetKit
import SwiftUI

struct MPMMEntry: TimelineEntry {
    let date: Date
}

struct MPMMProvider: TimelineProvider {
    func placeholder(in context: Context) -> MPMMEntry {
        MPMMEntry(date: Date())
    }

    func getSnapshot(in context: Context, completion: @escaping (MPMMEntry) -> Void) {
        completion(MPMMEntry(date: Date()))
    }

    func getTimeline(in context: Context, completion: @escaping (Timeline<MPMMEntry>) -> Void) {
        completion(Timeline(entries: [MPMMEntry(date: Date())], policy: .never))
    }
}

struct MPMMWidget: Widget {
    let kind = "MPMMWidget"

    var body: some WidgetConfiguration {
        StaticConfiguration(kind: kind, provider: MPMMProvider()) { entry in
            MPMMWidgetEntryView(entry: entry)
        }
        .configurationDisplayName("MPMM")
        .description("ワンタップで録音を開始します")
        .supportedFamilies([.systemSmall, .accessoryCircular, .accessoryRectangular])
    }
}

struct MPMMWidgetEntryView: View {
    let entry: MPMMEntry
    @Environment(\.widgetFamily) var family

    // アプリのMPMMTheme.danger・backgroundと同じ色。Theme.swiftはウィジェットのターゲットに含まれない。
    private static let recordRed = Color(red: 1, green: 0x44 / 255, blue: 0x33 / 255)
    private static let appBlack = Color(red: 0x0A / 255, green: 0x0A / 255, blue: 0x0B / 255)

    var body: some View {
        switch family {
        case .systemSmall:
            Link(destination: URL(string: "mpmm://startRecording")!) {
                VStack(spacing: 12) {
                    // SCR-01の録音ボタンと同じ見た目にする。
                    ZStack {
                        Circle().stroke(Self.recordRed.opacity(0.35), lineWidth: 3).frame(width: 80, height: 80)
                        Circle().fill(Self.recordRed).frame(width: 68, height: 68)
                        Image(systemName: "mic.fill").font(.system(size: 26)).foregroundStyle(.white)
                    }
                    Text("録音を開始")
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(.white)
                }
            }
            .containerBackground(Self.appBlack, for: .widget)

        case .accessoryCircular:
            ZStack {
                AccessoryWidgetBackground()
                Image(systemName: "mic.fill")
                    .font(.system(size: 20))
            }
            .widgetURL(URL(string: "mpmm://startRecording")!)
            .containerBackground(.fill.tertiary, for: .widget)

        case .accessoryRectangular:
            HStack(spacing: 8) {
                Image(systemName: "mic.fill")
                    .font(.system(size: 18))
                VStack(alignment: .leading, spacing: 2) {
                    Text("MPMM")
                        .font(.headline)
                    Text("タップして録音")
                        .font(.caption2)
                }
            }
            .widgetURL(URL(string: "mpmm://startRecording")!)
            .containerBackground(.fill.tertiary, for: .widget)

        default:
            EmptyView()
                .containerBackground(.fill.tertiary, for: .widget)
        }
    }
}
