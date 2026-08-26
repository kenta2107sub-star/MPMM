import UIKit
import SwiftUI
import UniformTypeIdentifiers

class ShareViewController: UIViewController {
    override func viewDidLoad() {
        super.viewDidLoad()
        loadSharedAudio { [weak self] fileURL in
            guard let self else { return }
            let hostingController = UIHostingController(rootView: ShareExtensionView(
                fileURL: fileURL,
                onAdd: { self.handleAdd(fileURL: fileURL) },
                onCancel: { self.extensionContext?.completeRequest(returningItems: nil) }
            ))
            self.addChild(hostingController)
            hostingController.view.frame = self.view.bounds
            hostingController.view.autoresizingMask = [.flexibleWidth, .flexibleHeight]
            self.view.addSubview(hostingController.view)
            hostingController.didMove(toParent: self)
        }
    }

    // MARK: - 共有アイテムの読み込み
    private func loadSharedAudio(completion: @escaping (URL?) -> Void) {
        guard
            let item = extensionContext?.inputItems.first as? NSExtensionItem,
            let provider = item.attachments?.first(where: { $0.hasItemConformingToTypeIdentifier(UTType.audio.identifier) })
        else {
            completion(nil)
            return
        }
        provider.loadFileRepresentation(forTypeIdentifier: UTType.audio.identifier) { url, error in
            // loadFileRepresentationが渡すURLはコールバック終了後に無効になるため、
            // 一時ディレクトリへ即座にコピーしてから使う
            guard let url, error == nil else {
                DispatchQueue.main.async { completion(nil) }
                return
            }
            let tempURL = FileManager.default.temporaryDirectory.appendingPathComponent(url.lastPathComponent)
            try? FileManager.default.removeItem(at: tempURL)
            try? FileManager.default.copyItem(at: url, to: tempURL)
            DispatchQueue.main.async { completion(tempURL) }
        }
    }

    // MARK: - 「追加」タップ時（FR-21処理フロー・ステップ5）
    private func handleAdd(fileURL: URL?) {
        guard
            let fileURL,
            let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PendingImportService.appGroupIdentifier)
        else {
            extensionContext?.completeRequest(returningItems: nil)
            return
        }
        let pendingDir = containerURL.appendingPathComponent("PendingImports", isDirectory: true)
        try? FileManager.default.createDirectory(at: pendingDir, withIntermediateDirectories: true)
        let destinationURL = pendingDir.appendingPathComponent("\(UUID().uuidString).m4a")
        try? FileManager.default.copyItem(at: fileURL, to: destinationURL)
        extensionContext?.completeRequest(returningItems: nil)
    }
}
