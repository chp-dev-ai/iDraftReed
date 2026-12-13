import AppKit

@MainActor
enum SidebarFileActions {
    static func buildMenu(for url: URL, isDirectory: Bool, isRoot: Bool,
                          target: AnyObject,
                          openInFinder: Selector,
                          copyPath: Selector,
                          newFile: Selector?,
                          rename: Selector,
                          delete: Selector) -> NSMenu {
        let menu = NSMenu()
        let finderTitle = isDirectory ? L10n.text("Open in Finder") : L10n.text("Reveal in Finder")
        let finderItem = menu.addItem(withTitle: finderTitle, action: openInFinder, keyEquivalent: "")
        finderItem.target = target
        finderItem.representedObject = url

        let copyItem = menu.addItem(withTitle: L10n.text("Copy Path"), action: copyPath, keyEquivalent: "")
        copyItem.target = target
        copyItem.representedObject = url

        if isDirectory, let newFile {
            menu.addItem(.separator())
            let newItem = menu.addItem(withTitle: L10n.text("New File…"), action: newFile, keyEquivalent: "")
            newItem.target = target
            newItem.representedObject = url
        }

        if !isRoot {
            if !isDirectory || newFile == nil { menu.addItem(.separator()) }
            let renameItem = menu.addItem(withTitle: L10n.text("Rename…"), action: rename, keyEquivalent: "")
            renameItem.target = target
            renameItem.representedObject = url

            menu.addItem(.separator())
            let deleteTitle = isDirectory ? L10n.text("Delete Folder…") : L10n.text("Delete File…")
            let deleteItem = menu.addItem(withTitle: deleteTitle, action: delete, keyEquivalent: "")
            deleteItem.target = target
            deleteItem.representedObject = url
        }

        return menu
    }

    static func openInFinder(_ url: URL, isDirectory: Bool) {
        if isDirectory {
            NSWorkspace.shared.selectFile(nil, inFileViewerRootedAtPath: url.path)
        } else {
            NSWorkspace.shared.activateFileViewerSelecting([url])
        }
    }

    static func copyPath(_ url: URL) {
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(url.path, forType: .string)
    }

    static func promptNewFile(in directory: URL, window: NSWindow?, onCreated: @escaping (URL) -> Void) {
        let defaultName = "Untitled.\(AppPreferences.newFileExtension)"
        promptName(
            title: L10n.text("New File"),
            message: L10n.format("Create a new Markdown file in “%@”.", directory.lastPathComponent),
            confirmTitle: L10n.text("Create"),
            initialValue: defaultName,
            selectStemOnly: true,
            window: window
        ) { rawName in
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("/") else { return }
            let fileName: String
            if (trimmed as NSString).pathExtension.isEmpty {
                fileName = "\(trimmed).\(AppPreferences.newFileExtension)"
            } else {
                fileName = trimmed
            }
            let targetURL = directory.appendingPathComponent(fileName, isDirectory: false)
            guard !FileManager.default.fileExists(atPath: targetURL.path) else {
                presentError(L10n.format("“%@” already exists.", fileName), in: window)
                return
            }
            do {
                try Data().write(to: targetURL, options: .withoutOverwriting)
                DirectoryIndex.shared.invalidate(directory)
                onCreated(targetURL)
            } catch {
                window?.presentError(error)
            }
        }
    }

    static func promptRename(_ url: URL, isDirectory: Bool, window: NSWindow?, onRenamed: @escaping (URL) -> Void) {
        let currentName = url.lastPathComponent
        promptName(
            title: L10n.text("Rename"),
            message: L10n.format("Enter a new name for “%@”.", currentName),
            confirmTitle: L10n.text("Rename"),
            initialValue: currentName,
            selectStemOnly: !isDirectory,
            window: window
        ) { rawName in
            let trimmed = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !trimmed.isEmpty, !trimmed.contains("/"), trimmed != currentName else { return }
            let parent = url.deletingLastPathComponent()
            let newURL = parent.appendingPathComponent(trimmed, isDirectory: isDirectory)
            guard !FileManager.default.fileExists(atPath: newURL.path) else {
                presentError(L10n.format("“%@” already exists.", trimmed), in: window)
                return
            }
            do {
                try FileManager.default.moveItem(at: url, to: newURL)
                DirectoryIndex.shared.invalidate(parent)
                DocumentWorkspace.handleRenamedURL(url, to: newURL, isDirectory: isDirectory)
                onRenamed(newURL)
            } catch {
                window?.presentError(error)
            }
        }
    }

    static func promptDelete(_ url: URL, isDirectory: Bool, window: NSWindow?, onDeleted: @escaping () -> Void) {
        let alert = NSAlert()
        alert.messageText = isDirectory
            ? L10n.format("Move folder “%@” to the Trash?", url.lastPathComponent)
            : L10n.format("Move “%@” to the Trash?", url.lastPathComponent)
        alert.informativeText = L10n.text("You can restore it from the Trash later.")
        let deleteButton = alert.addButton(withTitle: L10n.text("Move to Trash"))
        deleteButton.hasDestructiveAction = true
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"

        let handle: (NSApplication.ModalResponse) -> Void = { response in
            guard response == .alertFirstButtonReturn else { return }
            do {
                try FileManager.default.trashItem(at: url, resultingItemURL: nil)
                DirectoryIndex.shared.invalidate(url.deletingLastPathComponent())
                DocumentWorkspace.handleTrashedURL(url, isDirectory: isDirectory)
                onDeleted()
            } catch {
                window?.presentError(error)
            }
        }
        if let window {
            alert.beginSheetModal(for: window, completionHandler: handle)
        } else {
            handle(alert.runModal())
        }
    }

    private static func promptName(title: String, message: String, confirmTitle: String,
                                   initialValue: String, selectStemOnly: Bool,
                                   window: NSWindow?, onConfirm: @escaping (String) -> Void) {
        let alert = NSAlert()
        alert.messageText = title
        alert.informativeText = message
        alert.addButton(withTitle: confirmTitle)
        alert.addButton(withTitle: L10n.text("Cancel")).keyEquivalent = "\u{1b}"

        let field = NSTextField(frame: NSRect(x: 0, y: 0, width: 260, height: 24))
        field.stringValue = initialValue
        alert.accessoryView = field
        alert.window.initialFirstResponder = field

        let selectRange: () -> Void = {
            if selectStemOnly {
                let stemLength = (initialValue as NSString).deletingPathExtension.utf16.count
                if stemLength > 0 {
                    field.currentEditor()?.selectedRange = NSRange(location: 0, length: stemLength)
                }
            }
        }

        if let window {
            alert.beginSheetModal(for: window) { response in
                if response == .alertFirstButtonReturn {
                    onConfirm(field.stringValue)
                }
            }
            DispatchQueue.main.async { selectRange() }
        } else {
            DispatchQueue.main.async { selectRange() }
            if alert.runModal() == .alertFirstButtonReturn {
                onConfirm(field.stringValue)
            }
        }
    }

    private static func presentError(_ message: String, in window: NSWindow?) {
        let alert = NSAlert()
        alert.messageText = message
        alert.addButton(withTitle: L10n.text("OK"))
        if let window {
            alert.beginSheetModal(for: window)
        } else {
            alert.runModal()
        }
    }
}
