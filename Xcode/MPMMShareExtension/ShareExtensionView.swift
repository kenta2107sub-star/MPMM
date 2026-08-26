import SwiftUI

struct ShareExtensionView: View {
    let fileURL: URL?
    let onAdd: () -> Void
    let onCancel: () -> Void

    var body: some View {
        VStack(spacing: 20) {
            Text("MPMMに追加")
                .font(.headline)

            if let fileURL {
                Text(fileURL.lastPathComponent)
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
            } else {
                // FR-21 エラー②：音声ファイルとして読み込めなかった場合
                Text("このファイルは追加できません")
                    .foregroundStyle(.red)
            }

            HStack(spacing: 16) {
                Button("キャンセル", role: .cancel, action: onCancel)
                Spacer()
                if fileURL != nil {
                    Button("追加", action: onAdd)
                        .buttonStyle(.borderedProminent)
                }
            }
        }
        .padding()
    }
}
