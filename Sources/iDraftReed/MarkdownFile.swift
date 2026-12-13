import Foundation

struct MarkdownFile {
    enum LineEnding: String, CaseIterable {
        case lf, crlf

        var name: String { self == .lf ? "LF" : "CRLF" }
    }

    var text = ""
    private(set) var lineEnding: LineEnding = .lf
    private(set) var hasMixedLineEndings = false
    private var hasBOM = false
    private var verbatimOriginal: (text: String, data: Data)?

    init(lineEnding: LineEnding = .lf) {
        self.lineEnding = lineEnding
    }

    init(data: Data) throws {
        let bom: [UInt8] = [0xEF, 0xBB, 0xBF]
        hasBOM = data.starts(with: bom)
        let body = hasBOM ? data.dropFirst(bom.count) : data[...]
        guard !body.contains(0), let decoded = String(bytes: body, encoding: .utf8) else {
            throw CocoaError(.fileReadInapplicableStringEncoding, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("This document must be UTF-8 text without NUL characters.")
            ])
        }

        var firstEnding: LineEnding?
        var hasLoneCarriageReturn = false
        var previousByte: UInt8 = 0
        for byte in body {
            if previousByte == 13 && byte != 10 {
                hasLoneCarriageReturn = true
            }
            if byte == 10 {
                let ending: LineEnding = previousByte == 13 ? .crlf : .lf
                if let firstEnding {
                    hasMixedLineEndings = hasMixedLineEndings || firstEnding != ending
                } else {
                    firstEnding = ending
                }
            }
            previousByte = byte
        }

        text = decoded.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
        lineEnding = firstEnding ?? .lf
        if hasMixedLineEndings || hasLoneCarriageReturn {
            verbatimOriginal = (text, data)
        }
    }

    func encoded() throws -> Data {
        guard !text.utf8.contains(0) else {
            throw CocoaError(.fileWriteInapplicableStringEncoding, userInfo: [
                NSLocalizedDescriptionKey: L10n.text("Remove NUL characters before saving this document.")
            ])
        }
        if let verbatimOriginal, text.utf8.elementsEqual(verbatimOriginal.text.utf8) {
            return verbatimOriginal.data
        }
        let normalized = text.replacingOccurrences(of: "\r\n", with: "\n", options: .literal)
        let body = lineEnding == .crlf
            ? normalized.replacingOccurrences(of: "\n", with: "\r\n", options: .literal)
            : normalized
        var data = hasBOM ? Data([0xEF, 0xBB, 0xBF]) : Data()
        data.append(contentsOf: body.utf8)
        return data
    }
}
