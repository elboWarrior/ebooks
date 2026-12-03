import Foundation
import ImageIO
import UniformTypeIdentifiers

enum ImageDownload {
    // Pin the public address for the TLS connection, so a second DNS lookup cannot redirect it locally.
    private static func resolve(_ url: URL) throws -> (String, String) {
        guard url.scheme?.lowercased() == "https", url.port == nil || url.port == 443,
              url.user == nil, url.password == nil, let host = url.host?.lowercased(),
              host.range(of: #"^[a-z0-9][a-z0-9.-]*$"#, options: .regularExpression) != nil,
              host.contains("."), !host.hasSuffix(".local"), !host.hasSuffix(".localhost"),
              !url.absoluteString.contains("\\") else { throw OfflineError("Only public HTTPS image addresses are supported.") }
        var hints = addrinfo()
        hints.ai_family = AF_UNSPEC
        hints.ai_socktype = SOCK_STREAM
        hints.ai_flags = AI_ADDRCONFIG
        var records: UnsafeMutablePointer<addrinfo>?
        guard getaddrinfo(host, "443", &hints, &records) == 0, let first = records else { throw URLError(.cannotFindHost) }
        defer { freeaddrinfo(first) }
        var addresses = [String]()
        var record: UnsafeMutablePointer<addrinfo>? = first
        while let current = record {
            defer { record = current.pointee.ai_next }
            guard let pointer = current.pointee.ai_addr else { continue }
            if current.pointee.ai_family == AF_INET6 {
                var ip = pointer.withMemoryRebound(to: sockaddr_in6.self, capacity: 1) { $0.pointee.sin6_addr }
                let octets = withUnsafeBytes(of: &ip) { Array($0) }
                guard octets[0] & 0xe0 == 0x20,
                      !(octets[0] == 0x20 && octets[1] == 0x01 && (octets[2] <= 1 || (octets[2] == 0x0d && octets[3] == 0xb8))),
                      !(octets[0] == 0x20 && octets[1] == 0x02),
                      !(octets[0] == 0x3f && octets[1] == 0xff && octets[2] < 16) else { continue }
                var buffer = [CChar](repeating: 0, count: Int(INET6_ADDRSTRLEN))
                guard inet_ntop(AF_INET6, &ip, &buffer, socklen_t(buffer.count)) != nil else { continue }
                addresses.append("[" + String(decoding: buffer.prefix { $0 != 0 }.map { UInt8(bitPattern: $0) }, as: UTF8.self) + "]")
                continue
            }
            guard current.pointee.ai_family == AF_INET else { continue }
            let address = pointer.withMemoryRebound(to: sockaddr_in.self, capacity: 1) { $0.pointee.sin_addr }
            let n = UInt32(bigEndian: address.s_addr)
            let a = n >> 24, b = (n >> 16) & 255, c = (n >> 8) & 255
            if a == 0 || a == 10 || a == 127 || a >= 224 ||
                (a == 100 && (64...127).contains(b)) || (a == 169 && b == 254) ||
                (a == 172 && (16...31).contains(b)) || (a == 192 && (b == 168 || b == 0 || (b == 88 && c == 99))) ||
                (a == 198 && (b == 18 || b == 19 || (b == 51 && c == 100))) ||
                (a == 203 && b == 0 && c == 113) { continue }
            addresses.append("\(a).\(b).\(c).\(n & 255)")
        }
        guard !addresses.isEmpty else { throw OfflineError("The host resolves to a private or reserved address.") }
        return (host, addresses.prefix(16).joined(separator: ","))
    }

    static func fetch(_ url: URL) throws -> EmbeddedImage {
        var current = url
        if url.scheme?.lowercased() == "http" {
            guard var components = URLComponents(url: url, resolvingAgainstBaseURL: false) else { throw URLError(.badURL) }
            components.scheme = "https"
            if components.port == 80 { components.port = nil }
            guard let upgraded = components.url else { throw URLError(.badURL) }
            current = upgraded
        }
        let file = FileManager.default.temporaryDirectory.appending(path: UUID().uuidString)
        defer { try? FileManager.default.removeItem(at: file) }
        for _ in 0..<4 {
            try Task.checkCancellation()
            let (host, ip) = try resolve(current)
            let task = Process(), status = Pipe()
            task.executableURL = URL(fileURLWithPath: "/usr/bin/curl")
            task.environment = [:]
            task.arguments = ["-q", "--silent", "--globoff", "--proxy", "", "--proto", "=https",
                              "--resolve", "\(host):443:\(ip)", "--connect-timeout", "6",
                              "--max-time", "20", "--max-filesize", "16777216", "--output", file.path,
                              "--write-out", "%{http_code}\n%{redirect_url}", "--", current.absoluteString]
            task.standardOutput = status
            try task.run()
            let reply = String(decoding: status.fileHandleForReading.readDataToEndOfFile(), as: UTF8.self)
                .split(separator: "\n", maxSplits: 1)
            task.waitUntilExit()
            guard task.terminationStatus == 0, let code = reply.first.flatMap({ Int($0) }) else { throw URLError(.cannotLoadFromNetwork) }
            if [301,302,303,307,308].contains(code), reply.count == 2,
               let next = URL(string: String(reply[1])), next.host?.lowercased() == host {
                current = next
                continue
            }
            guard code == 200 else { throw OfflineError("The image server refused the download or redirected to another host.") }
            return try sanitized(Data(contentsOf: file))
        }
        throw URLError(.httpTooManyRedirects)
    }

    static func sanitized(_ data: Data) throws -> EmbeddedImage {
        guard !data.isEmpty, data.count <= 16 << 20 else { throw OfflineError("Image exceeds the download limit.") }
        guard let source = CGImageSourceCreateWithData(data as CFData, nil),
              let identifier = CGImageSourceGetType(source),
              UTType(identifier as String)?.conforms(to: .image) == true else {
            return try staticSVG(data)
        }
        let count = CGImageSourceGetCount(source)
        guard (1...240).contains(count) else { throw OfflineError("Image has too many frames.") }
        let bytes = NSMutableData()
        guard let out = CGImageDestinationCreateWithData(bytes, UTType.png.identifier as CFString, count, nil) else { throw CocoaError(.fileWriteUnknown) }
        let groups = [kCGImagePropertyGIFDictionary, kCGImagePropertyPNGDictionary, kCGImagePropertyWebPDictionary, kCGImagePropertyHEICSDictionary]
        func timing(_ properties: CFDictionary?, key: String) -> NSNumber? {
            guard let properties = properties as? [CFString: Any] else { return nil }
            return groups.compactMap { (properties[$0] as? [String: Any])?[key] as? NSNumber }.first
        }
        if count > 1 {
            let loops = timing(CGImageSourceCopyProperties(source, nil), key: "LoopCount") ?? 0
            CGImageDestinationSetProperties(out, [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGLoopCount: loops]] as CFDictionary)
        }
        var pixels = 0
        for index in 0..<count {
            let properties = CGImageSourceCopyPropertiesAtIndex(source, index, nil)
            let props = properties as? [CFString: Any]
            guard let w = props?[kCGImagePropertyPixelWidth] as? Int, let h = props?[kCGImagePropertyPixelHeight] as? Int,
                  w > 0, h > 0, w <= 40_000_000 / h else { throw OfflineError("Image has invalid or excessive dimensions.") }
            pixels += w * h
            guard pixels <= 64_000_000 else { throw OfflineError("Image exceeds the decoded pixel limit.") }
            let options: [CFString: Any] = [kCGImageSourceCreateThumbnailFromImageAlways: true,
                kCGImageSourceCreateThumbnailWithTransform: true, kCGImageSourceThumbnailMaxPixelSize: min(4096, max(w,h))]
            guard let frame = CGImageSourceCreateThumbnailAtIndex(source, index, options as CFDictionary),
                  CGImageSourceGetStatusAtIndex(source, index) == .statusComplete else { throw OfflineError("Image could not be decoded.") }
            let delay = timing(properties, key: "UnclampedDelayTime") ?? timing(properties, key: "DelayTime") ?? 0.1
            let metadata: CFDictionary? = count > 1 ? [kCGImagePropertyPNGDictionary: [kCGImagePropertyAPNGDelayTime: delay]] as CFDictionary : nil
            CGImageDestinationAddImage(out, frame, metadata)
            guard bytes.length <= 32 << 20 else { throw OfflineError("Decoded image exceeds the storage limit.") }
        }
        guard CGImageDestinationFinalize(out), bytes.length <= 32 << 20 else { throw OfflineError("Decoded image exceeds the storage limit.") }
        return EmbeddedImage(data: bytes as Data, ext: "png")
    }

    // Rebuild static SVG from geometry only. No scripts, external references, CSS, or XML declarations survive.
    private static func staticSVG(_ data: Data) throws -> EmbeddedImage {
        let invalid = OfflineError("Unsupported or active image content.")
        guard data.count <= 1 << 20, let text = String(data: data, encoding: .utf8),
              !text.contains("<!DOCTYPE"), !text.contains("<!ENTITY"),
              let root = try? XMLDocument(data: data, options: [.nodeLoadExternalEntitiesNever]).rootElement(),
              root.localName == "svg", root.uri == "http://www.w3.org/2000/svg" else { throw invalid }
        let elements: Set<String> = ["svg","g","defs","path","rect","circle","ellipse","line","polyline","polygon","linearGradient","radialGradient","stop","title","desc"]
        let attributes: Set<String> = ["id","viewBox","width","height","x","y","x1","y1","x2","y2","cx","cy","r","rx","ry","d","points","fill","fill-rule","stroke","stroke-width","stroke-linecap","stroke-linejoin","opacity","transform","offset","stop-color","stop-opacity","gradientUnits","gradientTransform","preserveAspectRatio"]
        var count = 0
        func clean(_ el: XMLElement, depth: Int) throws -> XMLElement {
            count += 1
            guard count <= 4000, depth <= 32, let name = el.localName, elements.contains(name) else { throw invalid }
            let copy = XMLElement(name: name)
            for attr in el.attributes ?? [] {
                guard let key = attr.name, attributes.contains(key), let value = attr.stringValue,
                      value.range(of: #"^[a-zA-Z0-9 .,#+%()\-]*$"#, options: .regularExpression) != nil else { throw invalid }
                if value.lowercased().contains("url"), value.range(of: #"^url\(#[a-zA-Z0-9-]+\)$"#, options: .regularExpression) == nil { throw invalid }
                copy.addAttribute(XMLNode.attribute(withName: key, stringValue: value) as! XMLNode)
            }
            for case let child as XMLElement in el.children ?? [] { copy.addChild(try clean(child, depth: depth+1)) }
            if name == "title" || name == "desc" { copy.stringValue = el.stringValue }
            return copy
        }
        let rebuilt = try clean(root, depth: 0)
        rebuilt.addNamespace(XMLNode.namespace(withName: "", stringValue: "http://www.w3.org/2000/svg") as! XMLNode)
        return EmbeddedImage(data: XMLDocument(rootElement: rebuilt).xmlData, ext: "svg")
    }
}
