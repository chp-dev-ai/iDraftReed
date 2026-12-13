import Foundation

enum CodeIndentation {
    private static let bracketLanguages: Set<String> = [
        "swift", "javascript", "js", "jsx", "typescript", "ts", "tsx", "json", "jsonc",
        "c", "cpp", "c++", "java", "go", "rust", "rs", "css"
    ]

    static func adjust(in text: NSString, block: NSRange, target: NSRange, language: String, width: Int = 4) -> String {
        let original = text.substring(with: target)
        let spaces = String(repeating: " ", count: width)
        guard bracketLanguages.contains(language), block.length <= CodeHighlight.blockLimit else {
            return original.components(separatedBy: "\n").map { line in
                let indentation = line.prefix { $0 == " " || $0 == "\t" }
                return indentation.replacingOccurrences(of: "\t", with: spaces) + line.dropFirst(indentation.count)
            }.joined(separator: "\n")
        }

        let body = text.substring(with: block)
        let masked = NSMutableString(string: body)
        let tokens = CodeHighlight.tokens(in: body, range: NSRange(location: 0, length: block.length),
                                          language: language, limit: block.length)
            .filter { $0.kind == .string || $0.kind == .comment }
        for token in tokens.reversed() {
            let mask = masked.substring(with: token.range).utf16.map { $0 == 10 ? "\n" : " " }.joined()
            masked.replaceCharacters(in: token.range, with: mask)
        }
        var offset = 0
        var stack: [Character] = []
        var output: [String] = []
        var tokenIndex = 0
        let lines = body.components(separatedBy: "\n")
        let codeLines = (masked as String).components(separatedBy: "\n")
        for (index, line) in lines.enumerated() {
            let code = codeLines[index].drop(while: \.isWhitespace)
            let visible = line.drop(while: { $0 == " " || $0 == "\t" })
            let leadingClosers = code.prefix { $0 == "}" || $0 == "]" || $0 == ")" }.count
            while tokenIndex < tokens.count, NSMaxRange(tokens[tokenIndex].range) <= offset { tokenIndex += 1 }
            let continuation = tokenIndex < tokens.count && tokens[tokenIndex].range.location < offset
            let indent = max(0, stack.count - leadingClosers)
            let lineStart = block.location + offset
            if lineStart >= target.location, lineStart < NSMaxRange(target) {
                output.append(visible.isEmpty || continuation ? line : String(repeating: " ", count: width * indent) + visible)
                if index + 1 < lines.count, lineStart + line.utf16.count < NSMaxRange(target) {
                    output.append("\n")
                }
            }
            for character in code {
                switch character {
                case "{": stack.append("}")
                case "[": stack.append("]")
                case "(": stack.append(")")
                case "}", "]", ")":
                    if stack.last == character { stack.removeLast() }
                default: break
                }
            }
            guard stack.count <= 64 else { return original }
            offset += line.utf16.count + 1
        }
        return output.joined()
    }
}
