import Foundation

// One bounded cache for directory metadata. File contents and unsaved edits stay outside it.
final class DirectoryIndex: @unchecked Sendable {
    static let shared = DirectoryIndex()

    struct Key: Hashable {
        let root: URL
        let showsHiddenFiles: Bool

        init(_ root: URL, showsHiddenFiles: Bool) {
            self.root = root.standardizedFileURL
            self.showsHiddenFiles = showsHiddenFiles
        }
    }

    struct Files {
        let urls: [URL]
        let limited: Bool
    }

    struct Child {
        let url: URL
        let directory: Bool
    }

    private let condition = NSCondition()
    private let previews = NSCache<NSURL, Preview>()
    private let files = Cache<Files>(limit: 16)
    private let children = Cache<[Child]>(limit: 128)
    static let freshness: TimeInterval = 12
    private var treeGeneration: UInt64 = 0

    var treeRevision: UInt64 {
        condition.lock()
        defer { condition.unlock() }
        return treeGeneration
    }

    // Accessed only while holding condition. In-flight entries carry their own
    // invalidation flag so unrelated directories can finish independently.
    private final class Cache<Value> {
        var entries: [Key: (time: TimeInterval, value: Value)] = [:]
        var inFlight: [Key: Bool] = [:]
        let limit: Int

        init(limit: Int) { self.limit = limit }

        func invalidate(where affects: (Key) -> Bool) {
            entries = entries.filter { !affects($0.key) }
            for key in Array(inFlight.keys) where affects(key) { inFlight[key] = true }
        }

        func store(_ value: Value, for key: Key) {
            if entries[key] == nil, entries.count >= limit,
               let oldest = entries.min(by: { $0.value.time < $1.value.time })?.key {
                entries.removeValue(forKey: oldest)
            }
            entries[key] = (ProcessInfo.processInfo.systemUptime, value)
        }
    }

    private final class Preview {
        let modified: Date?
        let size: Int?
        let text: String?

        init(modified: Date?, size: Int?, text: String?) {
            self.modified = modified
            self.size = size
            self.text = text
        }
    }

    private init() { previews.countLimit = 512 }

    func documents(_ key: Key, cancelled: () -> Bool, load: () -> Files) -> Files {
        value(in: files, for: key, cancelled: cancelled, load: load) ?? Files(urls: [], limited: false)
    }

    func tree(_ key: Key, load: () throws -> [Child]) rethrows -> [Child] {
        try value(in: children, for: key, cancelled: { false }, load: load) ?? []
    }

    private func value<Value>(in cache: Cache<Value>, for key: Key, cancelled: () -> Bool,
                              load: () throws -> Value) rethrows -> Value? {
        condition.lock()
        defer { condition.unlock() }
        while !cancelled() {
            if let entry = cache.entries[key], ProcessInfo.processInfo.systemUptime - entry.time < Self.freshness {
                return entry.value
            }
            guard cache.inFlight[key] == nil else {
                _ = condition.wait(until: Date().addingTimeInterval(0.1))
                continue
            }
            cache.inFlight[key] = false
            condition.unlock()
            let result: Value
            do {
                result = try load()
            } catch {
                condition.lock()
                let invalidated = cache.inFlight.removeValue(forKey: key) == true
                condition.broadcast()
                if invalidated { continue }
                throw error
            }
            condition.lock()
            let invalidated = cache.inFlight.removeValue(forKey: key) == true
            condition.broadcast()
            if invalidated { continue }
            cache.store(result, for: key)
            return cancelled() ? nil : result
        }
        return nil
    }

    func preview(_ url: URL, load: () -> String?) -> String? {
        let file = URL(fileURLWithPath: url.path)
        guard let info = try? file.resourceValues(forKeys: [.contentModificationDateKey, .fileSizeKey]) else { return nil }
        if let cached = previews.object(forKey: file as NSURL),
           cached.modified == info.contentModificationDate, cached.size == info.fileSize { return cached.text }
        let text = load()
        previews.setObject(Preview(modified: info.contentModificationDate, size: info.fileSize, text: text), forKey: file as NSURL)
        return text
    }

    func invalidate(_ folder: URL) {
        let prefix = folder.standardizedFileURL.pathComponents
        condition.lock()
        files.invalidate { key in
            let components = key.root.pathComponents
            return prefix.starts(with: components) || components.starts(with: prefix)
        }
        children.invalidate { $0.root.pathComponents.starts(with: prefix) }
        treeGeneration &+= 1
        condition.unlock()
    }
}
