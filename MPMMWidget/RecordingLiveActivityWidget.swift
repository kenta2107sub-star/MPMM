import ActivityKit
import WidgetKit
import SwiftUI

// MARK: - 録音中のライブアクティビティ（FR-19）

struct RecordingLiveActivityWidget: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: RecordingActivityAttributes.self) { context in
            HStack(spacing: 12) {
                Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .font(.title2)
                    .foregroundStyle(context.state.isPaused ? .gray : .red)

                elapsedText(for: context.state)
                    .font(.system(.title, design: .monospaced))
                    .foregroundStyle(.white)
                    .frame(maxWidth: .infinity, alignment: .center)

                HStack(spacing: 16) {
                    Button(intent: ToggleRecordingPauseIntent(recordingId: context.attributes.recordingId)) {
                        Image(systemName: context.state.isPaused ? "play.fill" : "pause.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                    Button(intent: StopRecordingIntent(recordingId: context.attributes.recordingId)) {
                        Image(systemName: "stop.fill")
                            .font(.title3)
                            .frame(width: 44, height: 44)
                    }
                }
                .buttonStyle(.borderedProminent)
                .tint(Color.white.opacity(0.15))
            }
            .padding(.horizontal, 16)
            .padding(.vertical, 20)
            .activityBackgroundTint(Color.black)
            .activitySystemActionForegroundColor(.white)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                        .foregroundStyle(context.state.isPaused ? .gray : .red)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    elapsedText(for: context.state)
                        .foregroundStyle(.white)
                }
                DynamicIslandExpandedRegion(.bottom) {
                    HStack {
                        Button(intent: ToggleRecordingPauseIntent(recordingId: context.attributes.recordingId)) {
                            Label(context.state.isPaused ? "再開" : "一時停止", systemImage: context.state.isPaused ? "play.fill" : "pause.fill")
                        }
                        Button(intent: StopRecordingIntent(recordingId: context.attributes.recordingId)) {
                            Label("停止", systemImage: "stop.fill")
                        }
                    }
                    .foregroundStyle(.white)
                }
            } compactLeading: {
                Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(context.state.isPaused ? .gray : .red)
            } compactTrailing: {
                elapsedText(for: context.state)
                    .foregroundStyle(.white)
            } minimal: {
                Image(systemName: context.state.isPaused ? "pause.circle.fill" : "record.circle.fill")
                    .foregroundStyle(context.state.isPaused ? .gray : .red)
            }
        }
    }

    @ViewBuilder
    private func elapsedText(for state: RecordingActivityAttributes.ContentState) -> some View {
        if state.isPaused {
            Text(formatted(state.pausedElapsedSeconds))
        } else {
            Text(timerInterval: state.effectiveStartDate...state.effectiveStartDate.addingTimeInterval(86400), countsDown: false)
        }
    }

    private func formatted(_ seconds: Double) -> String {
        let total = Int(seconds)
        return String(format: "%02d:%02d:%02d", total / 3600, (total % 3600) / 60, total % 60)
    }
}
