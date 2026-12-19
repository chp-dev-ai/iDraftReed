import Foundation

enum DirectorySearch {
    struct Hit {
        let url: URL
        let path: String
        let line: Int?
        let snippet: String?
        let range: NSRange?
    }

    struct Result {
        var hits: [Hit] = []
        var limited = false
        var unavailable = false
    }

    static let maximumFileBytes = 1024 * 1024
    private static let maximumEntries = 10_000
    private static let maximumTotalBytes = 64 * 1024 * 1024
    private static let maximumHits = 300
    private static let matchOptions: NSString.CompareOptions = [.caseInsensitive, .diacriticInsensitive, .widthInsensitive]

    static func match(_ query: String, in text: NSString, range: NSRange) -> NSRange {
        text.range(of: query, options: matchOptions, range: range)
    }

    static func documents(in root: URL, limit: Int = 1_000, showsHiddenFiles: Bool = false, cancelled: () -> Bool) -> (files: [URL], limited: Bool) {
        let indexed = indexedFiles(in: root, showsHiddenFiles: showsHiddenFiles, cancelled: cancelled)
        if indexed.urls.count <= limit { return (indexed.urls, indexed.limited) }
        return (Array(indexed.urls.prefix(limit)), true)
    }

    private static func indexedFiles(in root: URL, showsHiddenFiles: Bool, cancelled: () -> Bool) -> DirectoryIndex.Files {
        DirectoryIndex.shared.documents(.init(root, showsHiddenFiles: showsHiddenFiles), cancelled: cancelled) {
            var limited = false
            let keys: [URLResourceKey] = [.isRegularFileKey, .isSymbolicLinkKey]
            let options: FileManager.DirectoryEnumerationOptions = showsHiddenFiles
                ? [.skipsPackageDescendants] : [.skipsHiddenFiles, .skipsPackageDescendants]
            guard let entries = FileManager.default.enumerator(at: root, includingPropertiesForKeys: keys, options: options,
                    errorHandler: { _, _ in limited = true; return true }) else { return .init(urls: [], limited: true) }
            var files: [URL] = []
            for (index, entry) in entries.enumerated() {
                if index >= maximumEntries { limited = true; break }
                guard let url = entry as? URL, OpenLocations.isSupportedDocument(url),
                      let info = try? url.resourceValues(forKeys: Set(keys)),
                      info.isRegularFile == true, info.isSymbolicLink != true else { continue }
                files.append(url)
            }
            return .init(urls: files.sorted { $0.path.localizedStandardCompare($1.path) == .orderedAscending }, limited: limited)
        }
    }

    static func preview(of url: URL, snapshot: String?) -> String? {
        if snapshot == nil {
            return DirectoryIndex.shared.preview(url) { readPreview(of: url, snapshot: nil) }
        }
        return readPreview(of: url, snapshot: snapshot)
    }

    private static func readPreview(of url: URL, snapshot: String?) -> String? {
        let fragment: String
        if let snapshot {
            fragment = String(snapshot.prefix(1_024))
        } else {
            guard let file = try? FileHandle(forReadingFrom: url) else { return nil }
            defer { try? file.close() }
            guard let data = try? file.read(upToCount: 4_096) else { return nil }
            fragment = String(decoding: data, as: UTF8.self)
        }
        let preview = fragment.split(whereSeparator: \.isNewline)
            .lazy.map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }.prefix(2)
            .map { line in
                let unmarked = line.drop(while: { $0 == "#" }).drop(while: { $0.isWhitespace })
                return String(unmarked.prefix(120))
            }.joined(separator: "\n")
        return preview.isEmpty ? nil : preview
    }

    static func run(root: URL, query: String, snapshots: [URL: String], showsHiddenFiles: Bool = false, cancelled: () -> Bool) -> Result {
        var result = Result()
        let files = indexedFiles(in: root, showsHiddenFiles: showsHiddenFiles, cancelled: cancelled)
        result.limited = files.limited
        var scannedBytes = 0
        let normalizedRoot = root.standardizedFileURL.resolvingSymlinksInPath().pathComponents
        for url in files.urls {
            if cancelled() { break }
            if result.hits.count >= maximumHits { result.limited = true; break }
            let currentURL = URL(fileURLWithPath: url.path)
            let keys: Set<URLResourceKey> = [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]
            guard let info = try? currentURL.resourceValues(forKeys: keys) else {
                result.unavailable = true
                continue
            }
            guard info.isRegularFile == true, info.isSymbolicLink != true else { continue }
            let urlComponents = url.standardizedFileURL.resolvingSymlinksInPath().pathComponents
            let path: String
            if urlComponents.starts(with: normalizedRoot), urlComponents.count > normalizedRoot.count {
                path = urlComponents.dropFirst(normalizedRoot.count).joined(separator: "/")
            } else {
                path = url.lastPathComponent
            }
            let filename = url.lastPathComponent as NSString
            if match(query, in: filename, range: NSRange(location: 0, length: filename.length)).location != NSNotFound {
                result.hits.append(Hit(url: url, path: path, line: nil, snippet: nil, range: nil))
                if result.hits.count >= maximumHits { result.limited = true; break }
            }

            let snapshot = snapshots[url.standardizedFileURL]
            let size = snapshot?.utf8.count ?? info.fileSize ?? 0
            guard size <= maximumFileBytes else { result.limited = true; continue }
            guard scannedBytes + size <= maximumTotalBytes else { result.limited = true; break }
            let source: String
            if let snapshot {
                scannedBytes += size
                source = snapshot
            } else {
                guard let data = try? readBounded(url) else { result.unavailable = true; continue }
                scannedBytes += data.count
                guard scannedBytes <= maximumTotalBytes else { result.limited = true; break }
                guard data.count <= maximumFileBytes else { result.limited = true; continue }
                guard let file = try? MarkdownFile(data: data) else { result.unavailable = true; continue }
                source = file.text
            }
            appendMatches(query, source: source, url: url, path: path, result: &result, cancelled: cancelled)
            if result.hits.count >= maximumHits { result.limited = true; break }
        }
        return result
    }

    private static func readBounded(_ url: URL) throws -> Data {
        let file = try FileHandle(forReadingFrom: url)
        defer { try? file.close() }
        return try file.read(upToCount: maximumFileBytes + 1) ?? Data()
    }

    private static func appendMatches(_ query: String, source: String, url: URL, path: String,
                                      result: inout Result, cancelled: () -> Bool) {
        let text = source as NSString
        var cursor = 0
        var number = 1
        while cursor < text.length, result.hits.count < maximumHits, !cancelled() {
            var end = 0
            var contentsEnd = 0
            text.getLineStart(nil, end: &end, contentsEnd: &contentsEnd, for: NSRange(location: cursor, length: 0))
            let lineRange = NSRange(location: cursor, length: contentsEnd - cursor)
            var searchStart = lineRange.location
            while searchStart < contentsEnd, result.hits.count < maximumHits, !cancelled() {
                let remaining = NSRange(location: searchStart, length: contentsEnd - searchStart)
                let found = match(query, in: text, range: remaining)
                guard found.location != NSNotFound else { break }
                let start = max(cursor, found.location - 32)
                let limit = min(contentsEnd, start + 140)
                let context = text.rangeOfComposedCharacterSequences(for: NSRange(location: start, length: limit - start))
                let snippet = (start > cursor ? "…" : "") + text.substring(with: context) + (limit < contentsEnd ? "…" : "")
                result.hits.append(Hit(url: url, path: path, line: number, snippet: snippet, range: found))
                let nextStart = NSMaxRange(found)
                searchStart = nextStart > searchStart ? nextStart : searchStart + 1
            }
            cursor = end
            number += 1
        }
    }
}
