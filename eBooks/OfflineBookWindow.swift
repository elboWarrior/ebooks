import SwiftUI

struct OfflineBookWindow: View {
    let document: BookDocument
    let fileURL: URL?
    @State private var edited: BookDocument?
    @State private var scan: OfflineImages?
    @State private var asking = false
    @State private var downloading = false
    @State private var completed = 0
    @State private var saved = false
    @State private var message: String?
    @State private var revision = 0
    private var current: BookDocument { edited ?? document }

    var body: some View {
        BookWindow(book: current)
            .id(revision)
            .toolbar {
                if downloading {
                    HStack(spacing: 8) {
                        let total = scan?.urls.count ?? 1
                        Text(completed == total ? "Saving images…" : "Images \(completed)/\(total)")
                            .monospacedDigit().foregroundStyle(.secondary)
                        Button("Cancel download", systemImage: "xmark.circle") { downloading = false }
                            .labelStyle(.iconOnly).help("Cancel image download")
                    }
                } else if saved {
                    Label("Images saved", systemImage: "checkmark").labelStyle(.titleAndIcon)
                } else if scan?.urls.isEmpty == false {
                    Button("Offline Images…", systemImage: "photo.badge.arrow.down") { asking = true }
                }
            }
            .task(id: document.id) {
                guard document.isEPUB, fileURL != nil else { return }
                let data = document.data
                let result = await Task.detached(priority: .utility) { try? OfflineImages(data) }.value
                guard !Task.isCancelled else { return }
                scan = result
                asking = result?.urls.isEmpty == false && !UserDefaults.standard.bool(forKey: "skipOfflineImages." + document.id)
            }
            .sheet(isPresented: $asking) {
                if let scan {
                    ImageConsentSheet(urls: scan.urls, filename: fileURL?.lastPathComponent ?? document.title) {
                        UserDefaults.standard.set(true, forKey: "skipOfflineImages." + document.id)
                        asking = false
                    } download: {
                        asking = false
                        completed = 0
                        downloading = true
                    }
                }
            }
            .task(id: downloading) {
                guard downloading, let scan, let fileURL else { return }
                let original = current
                do {
                    var images = [URL: EmbeddedImage](), total = 0
                    var firstError: String?
                    for url in scan.urls {
                        try Task.checkCancellation()
                        do {
                            let image = try await Task.detached(priority: .utility) { try ImageDownload.fetch(url) }.value
                            total += image.data.count
                            guard total <= 96 << 20 else { throw OfflineError("The images exceed the per-book size limit.") }
                            images[url] = image
                        } catch { if firstError == nil { firstError = error.localizedDescription } }
                        try Task.checkCancellation()
                        completed += 1
                        if total > 96 << 20 { break }
                    }
                    guard !images.isEmpty else { throw OfflineError(firstError ?? "No images could be saved.") }
                    let imported = images
                    let bytes = try await Task.detached(priority: .utility) { try scan.embedding(imported, in: original.data) }.value
                    let remaining = try await Task.detached(priority: .utility) { try OfflineImages(bytes) }.value
                    try Task.checkCancellation()
                    do {
                        try Self.commit(bytes, to: fileURL, original: original)
                    } catch let error as NSError where error.domain == NSCocoaErrorDomain && error.code == NSFileWriteNoPermissionError {
                        let panel = NSOpenPanel()
                        panel.directoryURL = fileURL.deletingLastPathComponent()
                        panel.allowedContentTypes = [.epub]
                        panel.prompt = "Allow Update"
                        panel.message = "Select the open EPUB to allow eBooks to update this file."
                        guard panel.runModal() == .OK, let chosen = panel.url else { downloading = false; return }
                        guard chosen.standardizedFileURL == fileURL.standardizedFileURL else {
                            throw OfflineError("Select the original EPUB to save its images.")
                        }
                        try Self.commit(bytes, to: chosen, original: original)
                    }
                    edited = BookDocument(embedding: bytes, in: original)
                    self.scan = remaining
                    revision += 1
                    saved = remaining.urls.isEmpty
                    if !remaining.urls.isEmpty {
                        message = "Saved \(images.count) images. \(remaining.urls.count) remain online. " + (firstError ?? "")
                    }
                } catch {
                    if !Task.isCancelled { message = error.localizedDescription }
                }
                if !Task.isCancelled { downloading = false }
            }
            .task(id: saved) {
                guard saved else { return }
                try? await Task.sleep(for: .seconds(4))
                if !Task.isCancelled { saved = false }
            }
            .alert("Offline Images", isPresented: Binding(get: { message != nil }, set: { if !$0 { message = nil } })) {
                Button("OK") { message = nil }
            } message: { Text(message ?? "") }
    }

    static func commit(_ bytes: Data, to url: URL, original: BookDocument) throws {
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        var error: NSError?, failure: Error?
        NSFileCoordinator().coordinate(writingItemAt: url, options: .forReplacing, error: &error) { target in
            do {
                guard try Data(contentsOf: target) == original.data else {
                    throw OfflineError("The EPUB changed while the images were downloading. Reopen it and try again.")
                }
                // Persist the association before replacing the file. A crash cannot orphan the old annotations.
                let key = "offlineBook." + BookDocument.digest(bytes)
                let defaults = UserDefaults.standard
                let previous = defaults.string(forKey: key)
                do {
                    defaults.set(original.id, forKey: key)
                    guard defaults.synchronize() else { throw CocoaError(.fileWriteUnknown) }
                    try bytes.write(to: target, options: .atomic)
                } catch {
                    defaults.set(previous, forKey: key)
                    throw error
                }
            } catch { failure = error }
        }
        if let failure { throw failure }
        if let error { throw error }
    }
}
