import AppKit
import CryptoKit
import Security

private struct UpdateIndex: Decodable {
    let id: String
    let latestByPlatform: [String: String]
    let releases: [Release]

    struct Release: Decodable {
        let id, version: String
        let assets: [Asset]
    }

    struct Asset: Decodable {
        let name, platform, channel, url, sha256: String
        let size: Int
    }
}

private final class NoRedirects: NSObject, URLSessionTaskDelegate {
    func urlSession(_ session: URLSession, task: URLSessionTask,
                    willPerformHTTPRedirection response: HTTPURLResponse,
                    newRequest request: URLRequest,
                    completionHandler: @escaping (URLRequest?) -> Void) {
        completionHandler(nil)
    }
}

@MainActor
final class AppUpdater: ObservableObject {
    @Published private(set) var busy = false
    private let host = URL(string: "https://download.camille.studio")!

    func check() async {
        guard !busy else { return }
        busy = true
        defer { busy = false }
        let session = URLSession(configuration: .ephemeral, delegate: NoRedirects(), delegateQueue: nil)
        defer { session.finishTasksAndInvalidate() }
        do {
            let (data, response) = try await session.data(from: host.appending(path: "api/v1/ebooks.json"))
            try validate(response)
            let index = try JSONDecoder().decode(UpdateIndex.self, from: data)
            guard index.id == "ebooks", let latest = index.latestByPlatform["macos"],
                  let release = index.releases.first(where: { $0.id == latest }),
                  let build = Int(latest.split(separator: "-").last ?? ""),
                  latest == "\(release.version)-\(build)",
                  let installed = Bundle.main.object(forInfoDictionaryKey: "CFBundleVersion") as? String,
                  let installedBuild = Int(installed) else { throw URLError(.cannotParseResponse) }
            guard build > installedBuild else {
                alert("eBooks is up to date.")
                return
            }
            guard let asset = release.assets.first(where: {
                $0.platform == "macos" && $0.channel == "release" && $0.name == "macos-arm64.zip"
            }), asset.url == "/apps/ebooks/\(latest)/macos-arm64.zip", asset.size > 0 else {
                throw URLError(.cannotParseResponse)
            }
            guard alert("Install eBooks \(release.version)?",
                        "eBooks will download the update and quit after installation. Your books and notes stay on this Mac.",
                        confirm: "Update…") else { return }
            let app = Bundle.main.bundleURL
            let parent = app.deletingLastPathComponent()
            let panel = NSOpenPanel()
            panel.canChooseFiles = false
            panel.canChooseDirectories = true
            panel.directoryURL = parent
            panel.prompt = "Allow Update"
            panel.message = "Select the folder containing this copy of eBooks."
            guard panel.runModal() == .OK, let folder = panel.url else { return }
            guard folder.resolvingSymlinksInPath().standardizedFileURL.path == parent.resolvingSymlinksInPath().standardizedFileURL.path
            else { throw CocoaError(.fileWriteNoPermission) }
            let scoped = folder.startAccessingSecurityScopedResource()
            defer { if scoped { folder.stopAccessingSecurityScopedResource() } }
            let (archive, downloadResponse) = try await session.download(from: host.appending(path: String(asset.url.dropFirst())))
            defer { try? FileManager.default.removeItem(at: archive) }
            try validate(downloadResponse)
            let bytes = try Data(contentsOf: archive, options: .mappedIfSafe)
            guard bytes.count == asset.size,
                  SHA256.hash(data: bytes).map({ String(format: "%02x", $0) }).joined() == asset.sha256
            else { throw CocoaError(.fileReadCorruptFile) }
            try install(archive, beside: app, version: release.version, build: String(build))
            alert("eBooks has been updated.", "Open eBooks again to use version \(release.version).")
            NSApp.terminate(nil)
        } catch {
            alert("Couldn’t update eBooks", error.localizedDescription)
        }
    }

    private func validate(_ response: URLResponse) throws {
        guard let http = response as? HTTPURLResponse, http.statusCode == 200 else {
            throw URLError(.badServerResponse)
        }
    }

    private func install(_ archive: URL, beside app: URL, version: String, build: String) throws {
        let fm = FileManager.default
        let staging = app.deletingLastPathComponent().appending(path: ".ebooks-update-\(UUID().uuidString)")
        try fm.createDirectory(at: staging, withIntermediateDirectories: false)
        defer { try? fm.removeItem(at: staging) }
        let unpack = Process()
        unpack.executableURL = URL(fileURLWithPath: "/usr/bin/ditto")
        unpack.arguments = ["-x", "-k", archive.path, staging.path]
        try unpack.run()
        unpack.waitUntilExit()
        let candidate = staging.appending(path: "eBooks.app")
        guard unpack.terminationStatus == 0, let bundle = Bundle(url: candidate),
              bundle.bundleIdentifier == Bundle.main.bundleIdentifier,
              bundle.object(forInfoDictionaryKey: "CFBundleShortVersionString") as? String == version,
              bundle.object(forInfoDictionaryKey: "CFBundleVersion") as? String == build
        else { throw CocoaError(.fileReadCorruptFile) }
        var code: SecStaticCode?
        guard SecStaticCodeCreateWithPath(candidate as CFURL, [], &code) == errSecSuccess,
              let code, SecStaticCodeCheckValidity(code, [], nil) == errSecSuccess
        else { throw CocoaError(.fileReadCorruptFile) }
        // Both bundles are on the same volume. On failure the running copy stays in place.
        guard renamex_np(candidate.path, app.path, UInt32(RENAME_SWAP)) == 0 else {
            throw NSError(domain: NSPOSIXErrorDomain, code: Int(errno))
        }
    }

    @discardableResult
    private func alert(_ title: String, _ detail: String = "", confirm: String? = nil) -> Bool {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = detail
        alert.addButton(withTitle: confirm ?? "OK")
        if confirm != nil { alert.addButton(withTitle: "Cancel") }
        return alert.runModal() == .alertFirstButtonReturn
    }
}
