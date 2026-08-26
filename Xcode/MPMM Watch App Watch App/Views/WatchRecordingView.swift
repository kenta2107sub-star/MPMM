import SwiftUI

struct WatchRecordingView: View {
    @StateObject private var viewModel = WatchRecordingViewModel()

    var body: some View {
        VStack(spacing: 12) {
            if viewModel.isRecording {
                Text(formattedElapsed)
                    .font(.system(.title2, design: .monospaced))

                HStack(spacing: 16) {
                    Button {
                        if viewModel.isPaused {
                            viewModel.resumeRecording()
                        } else {
                            viewModel.pauseRecording()
                        }
                    } label: {
                        Image(systemName: viewModel.isPaused ? "play.fill" : "pause.fill")
                    }
                    .buttonStyle(.bordered)

                    Button {
                        Task { await viewModel.stopRecording() }
                    } label: {
                        Image(systemName: "stop.fill")
                    }
                    .buttonStyle(.borderedProminent)
                    .tint(.red)
                }

                if viewModel.isSyncing {
                    Text("iPhoneに送信中...")
                        .font(.caption2)
                }
            } else {
                Button {
                    Task { await viewModel.startRecording() }
                } label: {
                    Image(systemName: "mic.circle.fill")
                        .font(.system(size: 44))
                }
                .buttonStyle(.borderedProminent)
            }
        }
        .padding()
        .alert("エラー", isPresented: Binding(
            get: { viewModel.error != nil },
            set: { if !$0 { viewModel.error = nil } }
        )) {
            Button("OK") { viewModel.error = nil }
        } message: {
            Text(viewModel.error ?? "")
        }
    }

    private var formattedElapsed: String {
        let h = viewModel.elapsedSeconds / 3600
        let m = (viewModel.elapsedSeconds % 3600) / 60
        let s = viewModel.elapsedSeconds % 60
        return String(format: "%02d:%02d:%02d", h, m, s)
    }
}
