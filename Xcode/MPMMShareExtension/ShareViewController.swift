import UIKit
import SwiftUI
import UniformTypeIdentifiers

class ShareViewController: UIViewController {
    private var temporaryFolder: URL?

    override func viewDidLoad() {
        super.viewDidLoad()
        loadSharedAudio { [weak self] fileURL in
            guard let self else { return }
            let hostingController = UIHostingController(rootView: ShareExtensionView(
                fileURL: fileURL,
                onAdd: { [weak self] in self?.handleAdd(fileURL: fileURL) },
                onCancel: { [weak self] in self?.finish() }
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
            let manager = FileManager.default
            let folder = manager.temporaryDirectory.appendingPathComponent(UUID().uuidString, isDirectory: true)
            do {
                // FR-21：共有元が同名でも、別の共有操作が保持しているコピーに触れない。
                try manager.createDirectory(at: folder, withIntermediateDirectories: false)
                guard try url.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile == true else {
                    throw CocoaError(.fileReadUnsupportedScheme)
                }
                let tempURL = folder.appendingPathComponent(url.lastPathComponent)
                try manager.copyItem(at: url, to: tempURL)
                DispatchQueue.main.async {
                    self.temporaryFolder = folder
                    completion(tempURL)
                }
            } catch {
                try? manager.removeItem(at: folder)
                DispatchQueue.main.async { completion(nil) }
            }
        }
    }

    // MARK: - 「追加」タップ時（FR-21処理フロー・ステップ5）
    private func handleAdd(fileURL: URL?) {
        guard
            let fileURL,
            let containerURL = FileManager.default.containerURL(forSecurityApplicationGroupIdentifier: PendingImportService.appGroupIdentifier)
        else {
            finish(error: CocoaError(.fileNoSuchFile))
            return
        }
        do {
            try PendingImportService.enqueue(fileURL, in: containerURL)
            finish()
        } catch {
            finish(error: error)
        }
    }

    private func finish(error: Error? = nil) {
        if let temporaryFolder {
            try? FileManager.default.removeItem(at: temporaryFolder)
            self.temporaryFolder = nil
        }
        if let error {
            extensionContext?.cancelRequest(withError: error)
        } else {
            extensionContext?.completeRequest(returningItems: nil)
        }
    }
}
