import AppKit
import ImageIO

@MainActor
final class MarkdownImagePreview {
    static let shared = MarkdownImagePreview()
    private static let loader = DispatchQueue(label: "local.idraftreed.images", qos: .utility)
    private let images = NSCache<NSURL, NSImage>()
    private var pending: [URL: [ObjectIdentifier: (Bool) -> Void]] = [:]
    private var missing: [URL: TimeInterval] = [:]
    private var waitingForCapacity: [ObjectIdentifier: () -> Void] = [:]

    enum Lookup {
        case loaded(NSTextAttachment)
        case pending
        case missing
        case busy
    }

    init() {
        images.countLimit = 32
        images.totalCostLimit = 16 * 1024 * 1024
    }

    func attachment(for file: URL, owner: AnyObject, completed: @escaping (Bool) -> Void)
        -> Lookup {
        if let image = images.object(forKey: file as NSURL) {
            let attachment = NSTextAttachment()
            attachment.attachmentCell = NSTextAttachmentCell(imageCell: image)
            return .loaded(attachment)
        }
        let id = ObjectIdentifier(owner)
        if pending[file] != nil {
            pending[file]?[id] = completed
            return .pending
        }
        let now = ProcessInfo.processInfo.systemUptime
        guard missing[file].map({ now - $0 < 10 }) != true else { return .missing }
        guard pending.count < 8 else { return .busy }
        missing.removeValue(forKey: file)
        pending[file] = [id: completed]
        Self.loader.async { [weak self] in
            let thumbnail = Self.thumbnail(for: file)
            DispatchQueue.main.async { [weak self] in
                guard let self else { return }
                let callbacks = self.pending.removeValue(forKey: file) ?? [:]
                if let thumbnail {
                    let height = CGFloat(thumbnail.height)
                    let width = CGFloat(thumbnail.width)
                    let scale = min(1, min(520 / width, 360 / height))
                    let image = NSImage(cgImage: thumbnail, size: NSSize(width: width * scale, height: height * scale))
                    self.images.setObject(image, forKey: file as NSURL, cost: thumbnail.bytesPerRow * thumbnail.height)
                } else {
                    if self.missing.count >= 512 { self.missing.removeAll(keepingCapacity: true) }
                    self.missing[file] = ProcessInfo.processInfo.systemUptime
                }
                callbacks.values.forEach { $0(thumbnail != nil) }
                let retries = self.waitingForCapacity
                self.waitingForCapacity.removeAll()
                retries.values.forEach { $0() }
            }
        }
        return .pending
    }

    func notifyWhenCapacityAvailable(owner: AnyObject, retry: @escaping () -> Void) {
        waitingForCapacity[ObjectIdentifier(owner)] = retry
    }

    @discardableResult
    func cancelRequests(for owner: AnyObject) -> Bool {
        let id = ObjectIdentifier(owner)
        var cancelled = waitingForCapacity.removeValue(forKey: id) != nil
        for file in Array(pending.keys) where pending[file]?.removeValue(forKey: id) != nil {
            cancelled = true
        }
        return cancelled
    }

    nonisolated static func localFile(for reference: URL, document: URL?) -> URL? {
        let url: URL
        if reference.isFileURL {
            url = reference
        } else {
            guard reference.scheme == nil, let document,
                  let local = URL(string: reference.relativeString, relativeTo: document)?.absoluteURL,
                  local.isFileURL else { return nil }
            url = local
        }
        guard url.host == nil || url.host == "" || url.host == "localhost" else { return nil }
        return url.standardizedFileURL
    }

    nonisolated static func thumbnail(for file: URL) -> CGImage? {
        guard let info = try? file.resourceValues(forKeys: [.isRegularFileKey, .fileSizeKey]),
              info.isRegularFile == true, let size = info.fileSize, size <= 32 * 1024 * 1024,
              let source = CGImageSourceCreateWithURL(file as CFURL, [kCGImageSourceShouldCache: false] as CFDictionary) else {
            return nil
        }
        return CGImageSourceCreateThumbnailAtIndex(source, 0, [
            kCGImageSourceCreateThumbnailFromImageAlways: true,
            kCGImageSourceCreateThumbnailWithTransform: true,
            kCGImageSourceThumbnailMaxPixelSize: 1_024
        ] as CFDictionary)
    }
}
