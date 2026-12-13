import CryptoKit
import Foundation

/// Reuse the original PDF only for an exact saved revision. Nothing from
/// unsaved edits, file names or paths goes into the cache. A guessed copy of
/// the entire revision can derive the key, so this is not a document vault.
struct EngineDiagramCache {
    static let queue = DispatchQueue(label: "local.idraftreed.engine-diagrams", qos: .userInitiated)
    private static let limit = 24 * 1024 * 1024
    private static let maximumPDF = 4 * 1024 * 1024
    private static let directory: URL? = {
        guard let id = Bundle.main.bundleIdentifier else { return nil }
        return FileManager.default.urls(for: .cachesDirectory, in: .userDomainMask).first?
            .appendingPathComponent(id).appendingPathComponent("DiagramPDF")
    }()

    // Invalidate when the renderer, font environment or platform changes.
    private static let revision: Data? = {
        var hash = SHA256()
        let env = [ProcessInfo.processInfo.operatingSystemVersionString, Locale.current.identifier,
                   Locale.preferredLanguages.joined(separator: ",")]
        hash.update(data: Data(env.joined(separator: "\n").utf8))
        for file in ["renderer.html", "render.js", "mermaid.min.js"] {
            guard let url = Bundle.main.url(forResource: file, withExtension: nil, subdirectory: "Mermaid"),
                  let bytes = try? Data(contentsOf: url, options: .mappedIfSafe) else { return nil }
            hash.update(data: Data(SHA256.hash(data: bytes)))
        }
        return Data(hash.finalize())
    }()

    struct Entry {
        let file: URL
        let key: SymmetricKey

        func read() -> Data? {
            guard let attr = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
                  attr.isRegularFile == true, let size = attr.fileSize, size <= maximumPDF + 28,
                  let bytes = try? Data(contentsOf: file), bytes.count == size,
                  let box = try? AES.GCM.SealedBox(combined: bytes) else { return nil }
            return try? AES.GCM.open(box, using: key)
        }

        func save(_ pdf: Data) {
            guard pdf.count <= maximumPDF else { return }
            queue.async {
                guard let bytes = try? AES.GCM.seal(pdf, using: key).combined else { return }
                let folder = file.deletingLastPathComponent()
                let fm = FileManager.default
                do {
                    try fm.createDirectory(at: folder, withIntermediateDirectories: true,
                                           attributes: [.posixPermissions: 0o700])
                    try bytes.write(to: file, options: .atomic)
                    let keys: Set<URLResourceKey> = [.fileSizeKey, .contentModificationDateKey, .isRegularFileKey]
                    let files = try fm.contentsOfDirectory(at: folder, includingPropertiesForKeys: Array(keys))
                    let entries = files.compactMap { url -> (URL, Int, Date)? in
                        guard url.pathExtension == "sealed", let info = try? url.resourceValues(forKeys: keys),
                              info.isRegularFile == true else { return nil }
                        return (url, info.fileSize ?? 0, info.contentModificationDate ?? .distantPast)
                    }.sorted { $0.2 > $1.2 }
                    var used = 0
                    for (index, item) in entries.enumerated() {
                        used += item.1
                        if index >= 24 || used > limit { try? fm.removeItem(at: item.0) }
                    }
                } catch { /* A cache failure must never fail an open or save. */ }
            }
        }
    }

    struct Preview {
        let entry: Entry
        let pdf: Data?
    }

    static func prepare(document: String, layout: MarkdownLiveLayout, cancelled: () -> Bool) -> [Data: Preview] {
        guard layout.hasDiagrams, let directory, let revision else { return [:] }
        var hash = SHA256()
        hash.update(data: revision)
        hash.update(data: Data(document.utf8))
        let seed = SymmetricKey(data: Data(hash.finalize()))
        var output: [Data: Preview] = [:]
        var remaining = limit
        for line in layout.lines.values {
            if cancelled() || output.count >= 24 || remaining < maximumPDF { break }
            guard let diagram = line.diagram, diagram.opening == line.range.location,
                  let source = diagram.source else { continue }
            let data = Data(source.utf8)
            if output[data] != nil { continue }
            let key = HKDF<SHA256>.deriveKey(inputKeyMaterial: seed, info: data, outputByteCount: 32)
            let name = Data(HMAC<SHA256>.authenticationCode(for: Data("filename".utf8), using: key))
                .base64EncodedString().replacingOccurrences(of: "/", with: "_")
            let entry = Entry(file: directory.appendingPathComponent(name + ".sealed"), key: key)
            let pdf = entry.read()
            remaining -= pdf?.count ?? 0
            output[data] = Preview(entry: entry, pdf: pdf)
        }
        return output
    }
}
