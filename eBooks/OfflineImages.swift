import Foundation
import ZIPFoundation

struct OfflineError: LocalizedError {
    let message: String
    init(_ message: String) { self.message = message }
    var errorDescription: String? { message }
}

struct EmbeddedImage: Sendable {
    let data: Data
    let ext: String
    var mime: String { ext == "svg" ? "image/svg+xml" : "image/png" }
}

// Scan and rewrite archive entries in memory. Paths supplied by the EPUB never reach the filesystem.
struct OfflineImages: Sendable {
    let urls: [URL]
    private let package: String
    private let documents: [String: Data]

    private static func xml(_ data: Data) throws -> XMLDocument {
        guard data.range(of: Data("<!ENTITY".utf8)) == nil else {
            throw OfflineError("This EPUB uses custom XML entities and cannot be safely edited.")
        }
        return try XMLDocument(data: data, options: [.nodePreserveAll, .nodeLoadExternalEntitiesNever])
    }

    private static func read(_ entry: Entry, from archive: Archive) throws -> Data {
        guard entry.uncompressedSize <= 16 << 20 else { throw OfflineError("A book document is too large to inspect.") }
        var result = Data()
        let checksum = try archive.extract(entry) { chunk in
            guard result.count + chunk.count <= 16 << 20 else { throw OfflineError("Document size limit exceeded.") }
            result.append(chunk)
        }
        guard checksum == entry.checksum else { throw CocoaError(.fileReadCorruptFile) }
        return result
    }

    init(_ bytes: Data) throws {
        let archive = try Archive(data: bytes, accessMode: .read)
        guard archive["META-INF/signatures.xml"] == nil, archive["META-INF/rights.xml"] == nil,
              let container = archive["META-INF/container.xml"] else {
            throw OfflineError("Signed or protected publications cannot be edited.")
        }
        if let encryption = archive["META-INF/encryption.xml"] {
            let xml = try Self.xml(Self.read(encryption, from: archive))
            let methods = try xml.nodes(forXPath: "//*[local-name()='EncryptionMethod']/@Algorithm")
            guard !methods.isEmpty, methods.allSatisfy({ ["http://www.idpf.org/2008/embedding","http://ns.adobe.com/pdf/enc#RC"].contains($0.stringValue ?? "") }) else {
                throw OfflineError("This publication contains protected resources.")
            }
        }
        let roots = try Self.xml(Self.read(container, from: archive)).nodes(forXPath: "//*[local-name()='rootfile']/@full-path")
        guard roots.count == 1, let package = roots.first?.stringValue, archive[package] != nil else {
            throw OfflineError("Offline images require a single EPUB package.")
        }
        self.package = package
        var sources = [String: Data](), found = Set<URL>(), size = 0, paths = Set<String>()
        for entry in archive {
            guard paths.insert(entry.path).inserted, paths.count <= 30000 else { throw OfflineError("Invalid EPUB archive.") }
            let ext = (entry.path as NSString).pathExtension.lowercased()
            guard entry.path == package || ["xhtml","html","htm","svg","css"].contains(ext) else { continue }
            let data = try Self.read(entry, from: archive)
            size += data.count
            guard size <= 64 << 20 else { throw OfflineError("The EPUB exceeds the offline image scan limit.") }
            // Normal EPUBs with all-local resources need no XML parsing.
            guard String(decoding: data, as: UTF8.self).contains("//") || entry.path == package else { continue }
            var hasImage = false
            _ = try Self.transform(entry.path, data, package: package) { url in
                found.insert(url); hasImage = true; return nil
            }
            if hasImage || entry.path == package { sources[entry.path] = data }
        }
        guard found.count <= 250 else { throw OfflineError("This EPUB refers to more than 250 online images.") }
        urls = found.sorted { $0.absoluteString < $1.absoluteString }
        documents = sources
    }

    // Only image-bearing attributes and CSS declarations are candidates. Hyperlinks stay as written.
    private static func transform(_ path: String, _ data: Data, package: String,
                                  replace: (URL) -> String?) throws -> Data? {
        var changed = false
        func reference(_ text: String) -> String {
            let raw = text.trimmingCharacters(in: .whitespacesAndNewlines)
            guard let url = URL(string: raw.hasPrefix("//") ? "https:" + raw : raw),
                  ["https","http"].contains(url.scheme?.lowercased()), url.host != nil else { return text }
            guard let replacement = replace(url) else { return text }
            changed = true
            return replacement
        }
        func mapMatches(_ text: String, _ regex: NSRegularExpression, _ body: (String) -> String) -> String {
            let result = NSMutableString(string: text)
            for match in regex.matches(in: text, range: NSRange(location: 0, length: result.length)).reversed() {
                let range = match.range(at: 1)
                result.replaceCharacters(in: range, with: body((text as NSString).substring(with: range)))
            }
            return result as String
        }
        func css(_ text: String) -> String {
            mapMatches(text, imageDeclarations) { value in mapMatches(value, cssURLs, reference) }
        }
        if path.lowercased().hasSuffix(".css") {
            guard let original = String(data: data, encoding: .utf8) else { return nil }
            let updated = css(original)
            return changed ? Data(updated.utf8) : nil
        }
        let doc = try xml(data)
        let nodes = try doc.nodes(forXPath: "//*")
        for case let el as XMLElement in nodes {
            let tag = el.localName?.lowercased()
            for attr in el.attributes ?? [] {
                guard let value = attr.stringValue else { continue }
                let name = attr.localName?.lowercased()
                let result: String
                switch (tag, name) {
                case ("img","src"), ("image","href"), ("video","poster"):
                    result = reference(value)
                case ("img","srcset"), ("source","srcset"):
                    result = mapMatches(value, imageCandidates, reference)
                case ("item","href") where path == package && (el.attribute(forName: "media-type")?.stringValue?.hasPrefix("image/") == true):
                    result = reference(value)
                    if result != value { el.attribute(forName: "media-type")?.stringValue = result.hasSuffix(".svg") ? "image/svg+xml" : "image/png" }
                case (_, "style"): result = css(value)
                default: continue
                }
                if result != value { attr.stringValue = result }
            }
            if tag == "style", let value = el.stringValue {
                let updated = css(value)
                if value != updated { el.stringValue = updated }
            }
        }
        return changed ? doc.xmlData(options: [.nodePreserveAll]) : nil
    }

    private static let imageDeclarations = try! NSRegularExpression(pattern: #"(?i)(?:^|[;{])\s*(?:background(?:-image)?|border-image(?:-source)?|list-style(?:-image)?|(?:-webkit-)?mask(?:-image)?|content|cursor)\s*:\s*([^;}]+)"#)
    private static let cssURLs = try! NSRegularExpression(pattern: #"(?i)url\(\s*['"]?((?:https?:)?//[^)'"]+)['"]?\s*\)"#)
    private static let imageCandidates = try! NSRegularExpression(pattern: #"(?i)(?:^|,)\s*((?:https?:)?//[^\s,]+)"#)

    func embedding(_ images: [URL: EmbeddedImage], in bytes: Data) throws -> Data {
        let archive = try Archive(data: bytes, accessMode: .update)
        let folder = "ebooks-images-" + UUID().uuidString.lowercased()
        let prefix = package.split(separator: "/").dropLast().map(String.init)
        var locations = [URL: String]()
        func put(_ path: String, _ data: Data) throws {
            if let existing = archive[path] { try archive.remove(existing) }
            try archive.addEntry(with: path, type: .file, uncompressedSize: Int64(data.count), compressionMethod: .deflate) { pos, count in
                data.subdata(in: Int(pos)..<(Int(pos) + count))
            }
        }
        for (index, url) in urls.enumerated() {
            guard let image = images[url] else { continue }
            let name = "\(folder)/image-\(index).\(image.ext)"
            locations[url] = name
            try put((prefix + [name]).joined(separator: "/"), image.data)
        }
        for (path, data) in documents {
            let dir = path.split(separator: "/").dropLast().map(String.init)
            let common = zip(prefix,dir).prefix(while: { $0 == $1 }).count
            let route = Array(repeating: "..", count: dir.count - common) + Array(prefix.dropFirst(common))
            var updated = try Self.transform(path, data, package: package) { url in
                locations[url].map { (route + [$0]).joined(separator: "/") }
            }
            if path == package {
                let doc = try Self.xml(updated ?? data)
                guard let manifest = try doc.nodes(forXPath: "//*[local-name()='manifest']").first as? XMLElement else { throw CocoaError(.fileReadCorruptFile) }
                let existing = Set(try manifest.nodes(forXPath: "*[local-name()='item']/@href").compactMap(\.stringValue))
                for (url, name) in locations where !existing.contains(name) {
                    let item = XMLElement(name: manifest.prefix.map { $0.isEmpty ? "item" : $0 + ":item" } ?? "item")
                    for (key,value) in [("id","img-" + UUID().uuidString),("href",name),("media-type",images[url]!.mime)] {
                        item.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode)
                    }
                    manifest.addChild(item)
                }
                updated = doc.xmlData(options: [.nodePreserveAll])
            }
            if let updated { try put(path, updated) }
        }
        guard let output = archive.data else { throw CocoaError(.fileWriteUnknown) }
        return output
    }
}
