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

    var body: some View {
        switch family {
        case .systemSmall:
            Link(destination: URL(string: "mpmm://startRecording")!) {
                VStack(spacing: 8) {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 44))
                        .foregroundStyle(.white)
                    Text("タップして録音")
                        .font(.caption)
                        .foregroundStyle(.white)
                }
            }
            .containerBackground(.indigo, for: .widget)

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
