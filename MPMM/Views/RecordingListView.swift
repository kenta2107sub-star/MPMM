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
    @State private var searchText = ""
    @State private var isSearching = false
    @State private var now = Date()

    var body: some View {
        NavigationStack {
            Group {
                if recordings.isEmpty {
                    emptyState
                } else {
                    recordingList
                }
            }
            // 行に重ねず、下端に場所を取る。行を押すつもりで録音が始まるのを防ぐ。
            .safeAreaInset(edge: .bottom, spacing: 0) {
                if !isSearching || recordings.isEmpty {
                    recordButton
                        .padding(.top, 24)
                        .padding(.bottom, 10)
                        .frame(maxWidth: .infinity)
                        .contentShape(Rectangle())
                        .background {
                            LinearGradient(stops: [
                                .init(color: MPMMTheme.background.opacity(0), location: 0),
                                .init(color: MPMMTheme.background, location: 0.3)
                            ], startPoint: .top, endPoint: .bottom)
                            .ignoresSafeArea()
                        }
                }
            }
            // 検索中に最後の録音を消すと検索欄ごと消えるため、検索を終える。
            .onChange(of: recordings.isEmpty) { _, isEmpty in
                if isEmpty { isSearching = false; searchText = "" }
            }
            // 行の外に置く。名前の変更や日付の変わり目で行が動いても、開いている詳細を閉じない。
            .navigationDestination(for: Recording.self) { recording in
                RecordingDetailView(recording: recording, onDelete: { delete(recording) })
            }
            // 開いたまま日をまたいでも、「今日」「昨日」を正しく出す。
            .onReceive(NotificationCenter.default.publisher(for: .NSCalendarDayChanged).receive(on: DispatchQueue.main)) { _ in now = Date() }
            .onReceive(NotificationCenter.default.publisher(for: UIApplication.didBecomeActiveNotification)) { _ in now = Date() }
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
        .accessibilityLabel("録音を開始")
    }

    // MARK: - リスト

    private var filtered: [Recording] { recordings.filter { $0.matchesName(searchText) } }

    // 並びは作成日時の新しい順なので、同じ見出しは必ず続いている。
    private var sections: [(title: String, items: [Recording])] {
        filtered.reduce(into: []) { result, recording in
            let title = RecordingDates.section(for: recording.createdAt ?? now, now: now)
            if result.last?.title == title { result[result.count - 1].items.append(recording) }
            else { result.append((title, [recording])) }
        }
    }

    private var recordingList: some View {
        List {
            ForEach(sections, id: \.title) { section in
                Section {
                    ForEach(section.items) { row($0) }
                } header: {
                    Text(section.title)
                        .font(.subheadline.weight(.semibold))
                        .foregroundStyle(MPMMTheme.textSecondary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .padding(.top, 2)
                        .padding(.bottom, 6)
                        .listRowInsets(EdgeInsets(top: 0, leading: 20, bottom: 0, trailing: 20))
                        .background(MPMMTheme.background)
                }
            }
        }
        .listStyle(.plain)
        .listSectionSpacing(.compact)
        .searchable(text: $searchText, isPresented: $isSearching, placement: .navigationBarDrawer(displayMode: .automatic), prompt: "名前で探す")
        .overlay { if filtered.isEmpty { ContentUnavailableView.search(text: searchText) } }
        .scrollContentBackground(.hidden)
        .background(MPMMTheme.background)
    }

    private func row(_ recording: Recording) -> some View {
        NavigationLink(value: recording) {
            RecordingRowView(recording: recording, now: now)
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
    let now: Date
    @Environment(\.dynamicTypeSize) private var typeSize

    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(recording.displayTitle)
                .font(.headline)
                .foregroundStyle(MPMMTheme.textPrimary)
                .lineLimit(2)
            // 文字を大きくしたときと、進み具合（FR-22）が付いて1行に入らないときは、日時と状態を縦に積む。
            if typeSize.isAccessibilitySize {
                VStack(alignment: .leading, spacing: 6) { dateAndDuration; badge }
            } else {
                ViewThatFits(in: .horizontal) {
                    HStack(spacing: 8) { dateAndDuration; Spacer(minLength: 8); badge }
                    VStack(alignment: .leading, spacing: 6) { dateAndDuration; badge }
                }
            }
        }
        .padding(.vertical, 5)
        .accessibilityElement(children: .combine)
    }

    private var dateAndDuration: some View {
        Text([dateText, recording.formattedDuration].compactMap { $0 }.joined(separator: " ・ "))
            .font(.footnote)
            .foregroundStyle(MPMMTheme.textSecondary)
    }

    private var badge: some View {
        RecordingStatusBadge(recordingId: recording.id, status: recording.statusEnum)
    }

    // 見出しが「今日」「昨日」なら日付を、題名に時刻が入っているなら時刻を省く。
    private var dateText: String? {
        let date = recording.createdAt ?? Date()
        let day = Calendar.japanese.isDate(date, inSameDayAs: now) || RecordingDates.isYesterday(date, now: now) ? nil : RecordingDates.day(date)
        let parts = [day, recording.isUntitled ? nil : RecordingDates.time(date)].compactMap { $0 }
        return parts.isEmpty ? nil : parts.joined(separator: " ")
    }
}

// MARK: - Status Badge

/// 処理中の録音だけ、進み具合（FR-22）を1秒ごとに読み直す。
private struct RecordingStatusBadge: View {
    let recordingId: UUID?
    let status: RecordingStatus
    @ObservedObject private var progress = ProcessingProgressTracker.shared

    var body: some View {
        if let recordingId, status == .transcribing || status == .summarizing {
            TimelineView(.periodic(from: .now, by: 1)) { timeline in
                StatusBadge(status: status, percentText: progress.reading(for: recordingId, status: status, at: timeline.date)?.percentText)
            }
        } else {
            StatusBadge(status: status)
        }
    }
}

struct StatusBadge: View {
    let status: RecordingStatus
    var percentText: String? = nil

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
            Text([status.label, percentText].compactMap { $0 }.joined(separator: " "))
                .font(.caption.weight(.semibold))
                .monospacedDigit()
                .lineLimit(1)
                .fixedSize()
                .foregroundStyle(MPMMTheme.textSecondary)
        }
    }
}
