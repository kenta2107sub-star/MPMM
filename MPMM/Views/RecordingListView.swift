import SwiftUI
import CoreData

struct RecordingListView: View {

    @FetchRequest(
        sortDescriptors: [NSSortDescriptor(keyPath: \Recording.createdAt, ascending: false)],
        animation: .default
    )
    private var recordings: FetchedResults<Recording>

    @Environment(\.managedObjectContext) private var viewContext
    @EnvironmentObject private var transcriptionService: TranscriptionService

    @State private var showRecordingView = false
    @State private var showSettings = false
    @State private var deleteTarget: Recording?
    @State private var showDeleteAlert = false
    @State private var showDeleteError = false

    var body: some View {
        NavigationStack {
            ZStack(alignment: .bottom) {
                Group {
                    if recordings.isEmpty {
                        emptyState
                    } else {
                        recordingList
                    }
                }

                recordButton
                    .padding(.bottom, 32)
            }
            .background(MPMMTheme.background.ignoresSafeArea())
            .navigationTitle("MPMM")
            .navigationBarTitleDisplayMode(.large)
            .toolbar {
                ToolbarItem(placement: .navigationBarLeading) {
                    Button {
                        showSettings = true
                    } label: {
                        Image(systemName: "gear")
                            .foregroundStyle(MPMMTheme.textSecondary)
                    }
                }
            }
            .fullScreenCover(isPresented: $showRecordingView) {
                RecordingView()
                    .environment(\.managedObjectContext, viewContext)
                    .environmentObject(transcriptionService)
            }
            .sheet(isPresented: $showSettings) {
                SettingsView()
            }
            .alert("録音を削除しますか？", isPresented: $showDeleteAlert, presenting: deleteTarget) { target in
                Button("削除", role: .destructive) {
                    delete(target)
                }
                Button("キャンセル", role: .cancel) {}
            } message: { _ in
                Text("音声ファイル・文字起こし・要約がすべて削除されます。この操作は元に戻せません。")
            }
            .alert("録音を削除できませんでした", isPresented: $showDeleteError) {
                Button("OK", role: .cancel) {}
            } message: {
                Text("もう一度お試しください。")
            }
            .onReceive(NotificationCenter.default.publisher(for: .mpmmStartRecording)) { _ in
                showRecordingView = true
            }
        }
    }

    // MARK: - 録音ボタン

    private var recordButton: some View {
        Button {
            showRecordingView = true
        } label: {
            ZStack {
                Circle()
                    .stroke(MPMMTheme.danger.opacity(0.3), lineWidth: 3)
                    .frame(width: 84, height: 84)
                Circle()
                    .fill(MPMMTheme.danger)
                    .frame(width: 72, height: 72)
                    .shadow(color: MPMMTheme.danger.opacity(0.5), radius: 14, x: 0, y: 6)
                Image(systemName: "mic.fill")
                    .font(.system(size: 26))
                    .foregroundStyle(.white)
            }
        }
        .buttonStyle(.mpmmPress)
    }

    // MARK: - リスト

    private var recordingList: some View {
        List {
            ForEach(recordings) { recording in
                NavigationLink {
                    RecordingDetailView(
                        recording: recording,
                        onDelete: { delete(recording) }
                    )
                } label: {
                    RecordingRowView(recording: recording)
                }
                .listRowBackground(MPMMTheme.background)
                .listRowSeparatorTint(MPMMTheme.border)
                .swipeActions(edge: .trailing, allowsFullSwipe: false) {
                    Button(role: .destructive) {
                        deleteTarget = recording
                        showDeleteAlert = true
                    } label: {
                        Label("削除", systemImage: "trash")
                    }
                }
            }
        }
        .listStyle(.plain)
        .scrollContentBackground(.hidden)
        .background(MPMMTheme.background)
        .contentMargins(.bottom, 112, for: .scrollContent)
    }

    // MARK: - 空状態

    private var emptyState: some View {
        VStack(spacing: 18) {
            Image(systemName: "waveform")
                .font(.system(size: 40))
                .foregroundStyle(MPMMTheme.textTertiary)
            Text("録音がありません")
                .font(.mpmmDisplay(20, weight: .semibold))
                .foregroundStyle(MPMMTheme.textPrimary)
            Text("下の録音ボタンをタップして開始してください")
                .font(.subheadline)
                .foregroundStyle(MPMMTheme.textSecondary)
                .multilineTextAlignment(.center)
        }
        .padding()
        .frame(maxWidth: .infinity, maxHeight: .infinity)
        .background(MPMMTheme.background)
    }

    // MARK: - 削除（FR-12）

    private func delete(_ recording: Recording) {
        do {
            try recording.deleteWithAssociatedData(in: viewContext)
            Task { await CloudTranscriptionService.shared.cancelOrphanedUploads(context: viewContext) }
        } catch {
            showDeleteError = true
        }
        deleteTarget = nil
    }
}

// MARK: - Row

struct RecordingRowView: View {
    @ObservedObject var recording: Recording

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            Text(recording.title ?? "")
                .font(.mpmmDisplay(17, weight: .semibold))
                .foregroundStyle(MPMMTheme.textPrimary)
            HStack(spacing: 3) {
                Text("録音時間：")
                    .font(.caption)
                Text(recording.formattedDuration)
                    .font(.mpmmMono(12))
                Spacer()
                StatusBadge(status: recording.statusEnum)
            }
            .foregroundStyle(MPMMTheme.textSecondary)
        }
        .padding(.vertical, 6)
    }
}

// MARK: - Status Badge

struct StatusBadge: View {
    let status: RecordingStatus

    @State private var pulse = false

    private var isActive: Bool {
        status == .recording || status == .transcribing || status == .summarizing
    }

    var body: some View {
        HStack(spacing: 6) {
            Circle()
                .fill(status.color)
                .frame(width: 6, height: 6)
                .scaleEffect(pulse ? 1.6 : 1)
                .opacity(pulse ? 0.4 : 1)
                .animation(
                    isActive ? .easeInOut(duration: 0.9).repeatForever(autoreverses: true) : .default,
                    value: pulse
                )
                .onChange(of: isActive, initial: true) { _, active in pulse = active }
            Text(status.label)
                .font(.system(size: 11, weight: .semibold))
                .tracking(0.3)
                .foregroundStyle(MPMMTheme.textSecondary)
        }
    }
}
