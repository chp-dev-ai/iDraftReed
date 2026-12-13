import AppKit
import UniformTypeIdentifiers

extension MarkdownTextView {
    var contextBlocks: MarkdownBlocks? {
        let source = string as NSString
        let range = selectedRange()
        guard !hasMarkedText(), range.location != NSNotFound, NSMaxRange(range) <= source.length,
              contextHit >= 0, contextHit <= source.length else { return nil }
        return MarkdownBlocks(text: source, selection: range, hit: contextHit)
    }

    var selectedSource: String? {
        guard !hasMarkedText() else { return nil }
        let text = string as NSString
        let ranges = selectedRanges.map(\.rangeValue).filter { $0.length > 0 && NSMaxRange($0) <= text.length }
        return ranges.isEmpty ? nil : ranges.map { text.substring(with: $0) }.joined(separator: "\n")
    }

    static func clipboardMenu(target: MarkdownTextView? = nil) -> NSMenu {
        let menu = NSMenu(title: L10n.text("Copy / Paste As"))
        menu.autoenablesItems = target == nil
        for command in MarkdownClipboard.allCases {
            let item = menu.addItem(withTitle: L10n.text(command.rawValue), action: #selector(clipboardAction(_:)), keyEquivalent: "")
            item.representedObject = command
            item.target = target
            if let target { item.isEnabled = command.isAvailableInContextMenu && target.canUseClipboard(command) }
        }
        return menu
    }

    func canUseClipboard(_ command: MarkdownClipboard) -> Bool {
        if command == .pastePlain { return isEditable && canPasteText && !hasMarkedText() }
        return clipboardSource(for: command) != nil
    }

    private func clipboardSource(for command: MarkdownClipboard) -> String? {
        if let selectedSource { return selectedSource }
        guard !hasMarkedText(), selectedRanges.count == 1,
              command == .markdown || command == .plain else { return nil }
        let selection = selectedRange()
        guard selection.length == 0, selection.location <= string.utf16.count else { return nil }
        // Typora writes an empty text item for these commands at an insertion point.
        return ""
    }

    @objc func clipboardAction(_ sender: NSMenuItem) {
        guard let command = sender.representedObject as? MarkdownClipboard, canUseClipboard(command) else { return }
        guard sender.menu?.autoenablesItems != false || command.isAvailableInContextMenu else { return }
        if command == .pastePlain {
            pasteAsPlainText(sender)
            return
        }
        guard let raw = clipboardSource(for: command) else { return }
        let board = NSPasteboard.general
        switch command {
        case .markdown:
            TyporaClipboard.write(raw, formatted: formattedClipboardSelection() ?? raw, to: board)
        case .html:
            let source = formattedClipboardSelection() ?? raw
            TyporaClipboard.writeHTMLSource(MarkdownClipboard.html(for: source), to: board)
        case .plain:
            let source = formattedClipboardSelection() ?? raw
            let rendered = MarkdownClipboard.rendered(source)
            board.clearContents()
            board.setString(String(rendered.characters), forType: .string)
        case .simplified:
            TyporaClipboard.write(raw, formatted: formattedClipboardSelection() ?? raw, to: board, includeHTML: true)
        case .pastePlain: break
        }
    }

    var canInsertImage: Bool {
        editingContext?.edit(for: .image(URL(fileURLWithPath: "/"))) != nil
    }

    @objc func insertImage(_ sender: Any?) {
        guard canInsertImage, let window else { return }
        if AppPreferences.imageInsertion != .reference, documentURL == nil {
            window.presentError(Self.imageNeedsSavedDocument)
            return
        }
        let panel = NSOpenPanel()
        panel.allowedContentTypes = [.image]
        panel.canChooseFiles = true
        panel.canChooseDirectories = false
        panel.allowsMultipleSelection = true
        panel.beginSheetModal(for: window) { [weak self, weak panel] response in
            guard response == .OK, let urls = panel?.urls, let self else { return }
            do { try self.insertSelectedImages(at: urls) }
            catch { window.presentError(error) }
        }
    }

    static func isImageFile(_ url: URL) -> Bool {
        guard url.isFileURL, !url.hasDirectoryPath,
              let values = try? url.resolvingSymlinksInPath().resourceValues(forKeys: [.isRegularFileKey, .contentTypeKey]),
              values.isRegularFile == true else { return false }
        return values.contentType?.conforms(to: .image) == true ||
            UTType(filenameExtension: url.pathExtension)?.conforms(to: .image) == true
    }

    private static var imageNeedsSavedDocument: NSError {
        NSError(domain: NSCocoaErrorDomain, code: CocoaError.fileNoSuchFile.rawValue,
                userInfo: [NSLocalizedDescriptionKey: L10n.text("Save the document first to copy images into its folder.")])
    }

    private static func imageDirectory(beside document: URL, strategy: AppPreferences.ImageInsertion) -> URL? {
        let parent = document.deletingLastPathComponent()
        switch strategy {
        case .sharedAssets: return parent.appendingPathComponent("asserts", isDirectory: true)
        case .assets: return document.deletingPathExtension().appendingPathExtension("assets")
        case .beside: return parent
        case .reference: return nil
        }
    }

    @discardableResult
    func insertSelectedImages(at urls: [URL]) throws -> Bool {
        guard !urls.isEmpty, let context = editingContext else { return false }
        let strategy = AppPreferences.imageInsertion
        let directory = documentURL.flatMap { Self.imageDirectory(beside: $0, strategy: strategy) }
        if strategy != .reference, directory == nil { throw Self.imageNeedsSavedDocument }

        let manager = FileManager.default
        var created: [URL] = []
        var inserted = false
        defer {
            if !inserted {
                for file in created { try? manager.removeItem(at: file) }
            }
        }
        if let directory { try manager.createDirectory(at: directory, withIntermediateDirectories: true) }
        var edits: [MarkdownEdit] = []
        for url in urls {
            let original = url.resolvingSymlinksInPath()
            var destination = url
            if let directory {
                if original.deletingLastPathComponent().standardizedFileURL == directory.resolvingSymlinksInPath().standardizedFileURL {
                    destination = directory.appendingPathComponent(original.lastPathComponent)
                } else {
                    destination = directory.appendingPathComponent(url.lastPathComponent)
                    if manager.fileExists(atPath: destination.path) {
                        destination = directory.appendingPathComponent(UUID().uuidString + "-" + url.lastPathComponent)
                    }
                    try manager.copyItem(at: original, to: destination)
                    created.append(destination)
                }
            }
            let reference = relativeImageReference(to: destination)
            guard let edit = context.edit(for: .image(destination, reference: reference)) else { return false }
            edits.append(edit)
        }
        guard let first = edits.first else { return false }
        let replacement = edits.map(\.replacement).joined(separator: "\n")
        let selection = edits.count == 1 ? first.selection :
            NSRange(location: first.range.location + replacement.utf16.count, length: 0)
        inserted = apply(MarkdownEdit(range: first.range, replacement: replacement, selection: selection))
        return inserted
    }

    func insertImportedImage(_ image: NSImage, beside document: URL) -> Bool {
        guard let tiff = image.tiffRepresentation, let bitmap = NSBitmapImageRep(data: tiff),
              let png = bitmap.representation(using: .png, properties: [:]) else { return false }
        return insertImportedAttachment(png, extension: "png", beside: document)
    }

    func insertImportedAttachment(_ data: Data, extension fileExtension: String, beside document: URL) -> Bool {
        let strategy = fileExtension == "pdf" ? .assets : AppPreferences.imageInsertion
        let directory = Self.imageDirectory(beside: document, strategy: strategy) ??
            document.deletingPathExtension().appendingPathExtension("assets")
        let destination = directory.appendingPathComponent(UUID().uuidString).appendingPathExtension(fileExtension)
        let reference = relativeImageReference(to: destination)
        guard let edit = editingContext?.edit(for: .image(destination, reference: reference)) else { return false }
        do {
            try FileManager.default.createDirectory(at: directory, withIntermediateDirectories: true)
            try data.write(to: destination, options: .atomic)
            if apply(edit) { return true }
            try? FileManager.default.removeItem(at: destination)
            return false
        } catch {
            NSApplication.shared.presentError(error)
            return false
        }
    }

    private func relativeImageReference(to url: URL) -> String? {
        guard AppPreferences.relativeImagePaths, let documentURL, url.isFileURL else { return nil }
        let directory = documentURL.deletingLastPathComponent().standardizedFileURL.pathComponents
        let target = url.standardizedFileURL.pathComponents
        let prefix = zip(directory, target).prefix(while: { $0 == $1 }).count
        return (Array(repeating: "..", count: directory.count - prefix) + Array(target.dropFirst(prefix))).joined(separator: "/")
    }

    func makeTableMenu(blocks: MarkdownBlocks, table: MarkdownBlocks.Table) -> NSMenu {
        let menu = NSMenu(title: L10n.text("Table"))
        menu.autoenablesItems = false
        for action in MarkdownBlocks.TableAction.allCases {
            addContextItem(to: menu, title: L10n.text(action.rawValue), action: #selector(performTableAction(_:)),
                enabled: action == .copy || (isEditable && (action == .format || blocks.edit(action, table: table) != nil)), value: action)
        }
        return menu
    }

    func makeCodeMenu(blocks: MarkdownBlocks, code: MarkdownBlocks.Code) -> NSMenu {
        let menu = NSMenu(title: L10n.text("Code Tools"))
        menu.autoenablesItems = false
        for action in MarkdownBlocks.CodeAction.allCases where action != .delete {
            let enabled = action == .copy || (isEditable && (action == .indentBlock || code.includes(blocks.selection)))
            addContextItem(to: menu, title: L10n.text(action.rawValue), action: #selector(performCodeAction(_:)), enabled: enabled, value: action)
        }
        return menu
    }

    @objc func performCodeAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MarkdownBlocks.CodeAction,
              let blocks = contextBlocks, let code = blocks.code else { return }
        if action == .copy {
            putOnClipboard(blocks.text.substring(with: code.body))
        } else if isEditable, let edit = blocks.edit(action, code: code, indentWidth: AppPreferences.codeIndentWidth) {
            apply(edit)
        }
    }

    @objc private func performTableAction(_ sender: NSMenuItem) {
        guard let action = sender.representedObject as? MarkdownBlocks.TableAction,
              let blocks = contextBlocks, let table = contextTable(for: blocks) else { return }
        if action == .copy {
            let source = blocks.text.substring(with: table.range)
            TyporaClipboard.write(source, formatted: source, to: .general, includeHTML: true)
        } else if isEditable, let edit = blocks.edit(action, table: table) {
            applyTableStructureEdit(edit)
        }
    }

    private static let viewableFileExtensions: Set<String> = ["html", "htm", "pdf", "svg", "png", "jpeg", "jpg", "gif", "webp", "txt"]

    private func resolvedMarkdownLink(_ target: URL) -> URL? {
        if target.absoluteString.hasPrefix("#") {
            return URLComponents(url: target, resolvingAgainstBaseURL: false)?.fragment?.isEmpty == false ? target : nil
        }
        let resolved = target.scheme == nil ?
            documentURL.flatMap { URL(string: target.relativeString, relativeTo: $0)?.absoluteURL } : target
        guard let resolved else { return nil }
        switch resolved.scheme?.lowercased() {
        case "https", "http": return resolved.host?.isEmpty == false ? resolved : nil
        case "mailto": return resolved.absoluteString.count > "mailto:".count ? resolved : nil
        case "file":
            if let host = resolved.host, !host.isEmpty, host.lowercased() != "localhost" { return nil }
            return OpenLocations.isMarkdown(resolved) ||
                Self.viewableFileExtensions.contains(resolved.pathExtension.lowercased()) ? resolved : nil
        default: return nil
        }
    }

    func canFollowMarkdownLink(_ target: URL) -> Bool { resolvedMarkdownLink(target) != nil }

    func followMarkdownLink(_ target: URL) {
        guard let url = resolvedMarkdownLink(target) else { return }
        let fragment = URLComponents(url: url, resolvingAgainstBaseURL: true)?.fragment
        if url.absoluteString.hasPrefix("#") {
            if let fragment, revealAnchor?(fragment) == true { return }
            NSSound.beep()
        } else if url.isFileURL && OpenLocations.isMarkdown(url) {
            let file = URL(fileURLWithPath: url.path).standardizedFileURL.resolvingSymlinksInPath()
            if let fragment, file == documentURL?.standardizedFileURL.resolvingSymlinksInPath() {
                if revealAnchor?(fragment) != true { NSSound.beep() }
            } else {
                openDocumentLink?(file, fragment)
            }
        } else if ["http", "https"].contains(url.scheme?.lowercased() ?? "") {
            guard let window, window.attachedSheet == nil else { return }
            let alert = NSAlert()
            alert.messageText = L10n.text("Open this webpage?")
            alert.informativeText = url.absoluteString
            alert.addButton(withTitle: L10n.text("Open Webpage"))
            alert.addButton(withTitle: L10n.text("Cancel"))
            alert.beginSheetModal(for: window) { [weak self] response in
                guard response == .alertFirstButtonReturn, let self else { return }
                if !self.openExternalLink(url) { NSSound.beep() }
            }
        } else if !openExternalLink(url) {
            NSSound.beep()
        }
    }

    @objc func openLink(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL { followMarkdownLink(url) }
    }

    @objc func copyLink(_ sender: NSMenuItem) {
        if let url = sender.representedObject as? URL, let resolved = resolvedMarkdownLink(url) {
            putOnClipboard(resolved.absoluteString)
        }
    }

    @objc func editLink(_ sender: NSMenuItem) {
        guard let target = sender.representedObject as? MarkdownInlineSyntax.EditableLink,
              NSMaxRange(target.range) <= string.utf16.count,
              (string as NSString).substring(with: target.range) == target.markup else { return }
        presentLinkEditor(target, replacing: target.range)
    }

    func presentLinkEditor(_ target: MarkdownInlineSyntax.EditableLink, replacing range: NSRange) {
        guard isEditable, !hasMarkedText(), let window, window.attachedSheet == nil,
              NSMaxRange(range) <= string.utf16.count else { return }
        let source = string
        let alert = NSAlert()
        alert.messageText = L10n.text((source as NSString).substring(with: range) == target.markup ? "Edit Link…" : "Insert Link")
        alert.addButton(withTitle: L10n.text("Apply"))
        alert.addButton(withTitle: L10n.text("Cancel"))
        let form = NSView(frame: NSRect(x: 0, y: 0, width: 360, height: 108))
        let name = NSTextField(string: target.name)
        let address = NSTextField(string: target.address)
        for (title, field, y) in [(L10n.text("Link Name"), name, CGFloat(62)),
                                 (L10n.text("Link Address"), address, CGFloat(8))] {
            let label = NSTextField(labelWithString: title)
            label.frame = NSRect(x: 0, y: y + 24, width: 360, height: 18)
            field.frame = NSRect(x: 0, y: y, width: 360, height: 22)
            field.setAccessibilityLabel(title)
            form.addSubview(label)
            form.addSubview(field)
        }
        name.nextKeyView = address
        alert.accessoryView = form
        alert.window.initialFirstResponder = address
        alert.beginSheetModal(for: window) { [weak self] response in
            guard response == .alertFirstButtonReturn, let self, self.isEditable, self.string == source else { return }
            guard let replacement = target.replacement(name: name.stringValue, address: address.stringValue) else {
                NSSound.beep()
                return
            }
            guard replacement != (source as NSString).substring(with: range) else { return }
            self.apply(MarkdownEdit(range: range, replacement: replacement,
                                    selection: NSRange(location: range.location + replacement.utf16.count, length: 0)))
        }
    }

    @objc func lookUpSelection(_ sender: Any?) {
        guard let source = selectedSource else { return }
        showDefinition(for: NSAttributedString(string: source), at: contextPoint)
    }

    @objc func searchSelection(_ sender: Any?) {
        guard let query = selectedSource, query.utf8.count <= 4096,
              var url = URLComponents(string: "https://www.baidu.com/s") else { return }
        url.queryItems = [URLQueryItem(name: "wd", value: query)]
        if let address = url.url { NSWorkspace.shared.open(address) }
    }

    @objc func shareSelection(_ sender: Any?) {
        guard let source = selectedSource else { return }
        let picker = NSSharingServicePicker(items: [source])
        sharingPicker = picker
        picker.show(relativeTo: NSRect(origin: contextPoint, size: NSSize(width: 1, height: 1)), of: self, preferredEdge: .maxY)
    }

    @objc func revealCurrentDocument(_ sender: Any?) {
        revealDocument?()
    }

    func addContextItem(to menu: NSMenu, title: String, action: Selector, enabled: Bool, value: Any? = nil) {
        let item = menu.addItem(withTitle: title, action: action, keyEquivalent: "")
        item.target = self
        item.isEnabled = enabled
        item.representedObject = value
    }

    private func putOnClipboard(_ text: String) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
    }
}
