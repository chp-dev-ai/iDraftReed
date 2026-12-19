import Foundation

enum MarkdownInlineSyntax {
    struct Link {
        let range: NSRange
        let label: NSRange
        let url: URL

    }

    struct EditableLink {
        let range: NSRange
        let markup: String
        let label: NSRange
        let destination: NSRange

        var name: String { (markup as NSString).substring(with: label) }
        var address: String { (markup as NSString).substring(with: destination) }

        func replacement(name: String, address: String) -> String? {
            let value = address.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !value.isEmpty, let url = URL(string: value) else { return nil }
            let result = NSMutableString(string: markup)
            if value != self.address {
                // Angle brackets keep parentheses in a URL from becoming Markdown delimiters.
                let safe = url.relativeString.replacingOccurrences(of: "|", with: "%7C")
                let angled = destination.location > 0 && result.character(at: destination.location - 1) == 60
                result.replaceCharacters(in: destination, with: angled ? safe : "<\(safe)>")
            }
            if name != self.name {
                let caption = name.trimmingCharacters(in: .whitespacesAndNewlines)
                let display = caption.isEmpty ? value : caption
                let safe = display.replacingOccurrences(of: "\\", with: "\\\\")
                    .replacingOccurrences(of: "[", with: "\\[")
                    .replacingOccurrences(of: "]", with: "\\]")
                    .replacingOccurrences(of: "|", with: "\\|")
                result.replaceCharacters(in: label, with: safe)
            }
            return result as String
        }
    }

    struct Image {
        let range: NSRange
        let label: NSRange
        let url: URL
    }

    private static let referenceDefinition = regex(#"^ {0,3}\[[^\]\r\n]+\]:"#)
    private static let explicit = regex(#"(?<!!)(\[((?:\\.|[^\[\]\\\r\n])+)\](?:\((?:\\.|[^()\\\r\n]|\([^()\r\n]*\))*\)|\[[^\]\r\n]*\])?|<((?:https?://|mailto:)[^\s<>]+|[A-Z0-9.!#$%&'*+/=?^_`{|}~-]+@[A-Z0-9.-]+)>)"#, options: .caseInsensitive)
    private static let web = regex(#"(?<![\p{L}\p{N}_@])(?:https?://|www\.)[^\s<>\x22\x27，。；：！？、（）【】「」『』]+"#, options: .caseInsensitive)
    private static let email = regex(#"(?<![A-Z0-9._+@-])[A-Z0-9._+-]+@[A-Z0-9-]+(?:\.[A-Z0-9-]*[A-Z0-9])+"#, options: .caseInsensitive)
    private static let entity = regex(#"&(?:#[xX][0-9A-Fa-f]{1,6}|#[0-9]{1,7}|[A-Za-z][A-Za-z0-9]{1,31});"#)
    private static let escape = regex(#"\\[!-/:-@\[-`{-~]"#)
    private static let htmlTag = regex(#"</?[A-Za-z][^<>]*>"#)
    private static let lineBreakTag = regex(#"<br[ \t]*/?>"#, options: .caseInsensitive)
    private static let image = regex(#"(?<!!)\!\[[^\]\r\n]*\](?:\([^\r\n]*?\)|\[[^\]\r\n]*\])"#)
    private static let imageMarkup = regex(#"!\[([^\]\r\n]*)\](?:\((?:[^()\r\n]|\([^()\r\n]*\))*\)|\[[^\]\r\n]*\])?"#)
    private static let destinationMarkup = regex(#"^\]\([ \t]*(?:<([^<>\r\n]*)>|((?:\\.|[^\s()<>\\]|\([^()\r\n]*\))*))"#)

    static func images(in line: MarkdownLiveLayout.Line) -> [Image] {
        guard line.contentLength <= 16_384, line.role != .code, line.role != .fence,
              line.inline.contains(where: { $0.image != nil }) else { return [] }
        return imageMarkup.matches(in: line.raw, range: NSRange(location: 0, length: line.contentLength)).compactMap { match in
            let label = match.range(at: 1)
            guard let url = line.inline.first(where: {
                $0.image != nil && NSIntersectionRange(label, $0.range).length > 0
            })?.image else { return nil }
            return Image(range: match.range, label: label, url: url)
        }
    }

    static func portableMarkup(for image: Image, in raw: NSString, destination: URL) -> String {
        let address = destination.absoluteString
        let labelEnd = NSMaxRange(image.label)
        let suffix = raw.substring(with: NSRange(location: labelEnd, length: NSMaxRange(image.range) - labelEnd))
        if let match = destinationMarkup.firstMatch(in: suffix, range: NSRange(location: 0, length: suffix.utf16.count)) {
            let angled = match.range(at: 1).location != NSNotFound
            let target = match.range(at: angled ? 1 : 2)
            let markup = NSMutableString(string: raw.substring(with: image.range))
            markup.replaceCharacters(in: NSRange(location: labelEnd - image.range.location + target.location,
                                                  length: target.length),
                                     with: angled ? address : "<\(address)>")
            return markup as String
        }
        return "![\(raw.substring(with: image.label))](<\(address)>)"
    }

    static func editableLinks(in line: MarkdownLiveLayout.Line) -> [EditableLink] {
        guard line.raw.contains("](") else { return [] }
        let raw = line.raw as NSString
        return links(line, automatic: false).compactMap { link in
            let labelEnd = NSMaxRange(link.label)
            let suffix = raw.substring(with: NSRange(location: labelEnd, length: NSMaxRange(link.range) - labelEnd))
            guard let match = destinationMarkup.firstMatch(in: suffix, range: NSRange(location: 0, length: suffix.utf16.count))
            else { return nil }
            let destination = match.range(at: 1).location == NSNotFound ? match.range(at: 2) : match.range(at: 1)
            return EditableLink(range: NSRange(location: line.range.location + link.range.location, length: link.range.length),
                                markup: raw.substring(with: link.range),
                                label: NSRange(location: link.label.location - link.range.location, length: link.label.length),
                                destination: NSRange(location: labelEnd - link.range.location + destination.location,
                                                     length: destination.length))
        }
    }

    static func definitionWithDestination(_ line: String) -> Bool {
        let raw = line as NSString
        guard let match = referenceDefinition.firstMatch(in: line, range: NSRange(location: 0, length: raw.length)),
              !raw.substring(to: NSMaxRange(match.range)).contains("[^") else { return false }
        return !raw.substring(from: NSMaxRange(match.range)).trimmingCharacters(in: .whitespaces).isEmpty
    }

    static func mayContainBareLink(_ text: String) -> Bool {
        var schemeState = 0 // 0=none, 1=':', 2=':/'
        var wwwState = 0    // 0=none, 1='w', 2='ww', 3='www'
        for byte in text.utf8 {
            if byte == 64 { return true } // '@'
            if byte == 58 { // ':'
                schemeState = 1
            } else if byte == 47 { // '/'
                if schemeState == 2 { return true }
                schemeState = schemeState == 1 ? 2 : 0
            } else {
                schemeState = 0
            }
            if byte == 119 || byte == 87 { // 'w' or 'W'
                wwwState = min(3, wwwState + 1)
            } else if byte == 46 && wwwState == 3 { // '.'
                return true
            } else {
                wwwState = 0
            }
        }
        return false
    }

    static func links(_ line: MarkdownLiveLayout.Line) -> [Link] {
        links(line, automatic: true)
    }

    static func links(_ line: MarkdownLiveLayout.Line, automatic: Bool) -> [Link] {
        guard line.contentLength <= 16_384, line.role != .code, line.role != .fence,
              line.inline.contains(where: { $0.link != nil }) ||
                (automatic && mayContainBareLink(line.raw)) else { return [] }
        let raw = line.raw as NSString
        let body = NSRange(location: 0, length: line.contentLength)
        guard referenceDefinition.firstMatch(in: line.raw, range: body) == nil else { return [] }

        var excluded = line.inline.filter { $0.intent.contains(.code) }.map(\.range)
        excluded += image.matches(in: line.raw, range: body).map(\.range)
        var links: [Link] = []
        for match in explicit.matches(in: line.raw, range: body) {
            let label = match.range(at: 2).location != NSNotFound ? match.range(at: 2) : match.range(at: 3)
            guard !raw.substring(with: label).hasPrefix("^"), !isEscaped(match.range.location, in: raw),
                  !excluded.contains(where: { NSLocationInRange(match.range.location, $0) }),
                  let url = line.inline.first(where: {
                      $0.link != nil && NSIntersectionRange($0.range, label).length > 0
                  })?.link else { continue }
            links.append(Link(range: match.range, label: label, url: url))
        }
        guard automatic else { return links }
        excluded += links.map(\.range)
        excluded += htmlTag.matches(in: line.raw, range: body).map(\.range)
        for match in web.matches(in: line.raw, range: body) where !overlaps(match.range, excluded) {
            let displayed = trimWeb(raw.substring(with: match.range))
            let address = displayed.lowercased().hasPrefix("www.") ? "http://" + displayed : displayed
            guard let url = URL(string: address), let host = url.host, !host.isEmpty,
                  host.contains("."), !host.hasSuffix(".") else { continue }
            let range = NSRange(location: match.range.location, length: displayed.utf16.count)
            links.append(Link(range: range, label: range, url: url))
            excluded.append(range)
        }
        for match in email.matches(in: line.raw, range: body) where !overlaps(match.range, excluded) {
            let displayed = raw.substring(with: match.range)
            guard let url = URL(string: "mailto:" + displayed) else { continue }
            links.append(Link(range: match.range, label: match.range, url: url))
        }
        return links
    }

    static func lineBreaks(in line: MarkdownLiveLayout.Line, excluding markup: [NSRange] = []) -> [NSRange] {
        guard line.contentLength <= 16_384, line.raw.utf8.contains(60) else { return [] }
        let raw = line.raw as NSString
        let body = NSRange(location: 0, length: line.contentLength)
        guard referenceDefinition.firstMatch(in: line.raw, range: body) == nil else { return [] }
        let baseExcluded = markup + line.inline.filter { $0.intent.contains(.code) }.map(\.range)
        return lineBreakTag.matches(in: line.raw, range: body).compactMap { match in
            guard !overlaps(match.range, baseExcluded),
                  !isEscaped(match.range.location, in: raw) else { return nil }
            return match.range
        }
    }

    static func substitutions(in line: MarkdownLiveLayout.Line, excluding markup: [NSRange],
                              lineBreaks allowLineBreaks: Bool = true) -> [(NSRange, String)] {
        guard line.contentLength <= 16_384,
              line.raw.utf8.contains(where: { $0 == 92 || $0 == 38 || $0 == 60 }) else { return [] }
        let raw = line.raw as NSString
        let body = NSRange(location: 0, length: line.contentLength)
        guard referenceDefinition.firstMatch(in: line.raw, range: body) == nil else { return [] }
        let baseExcluded = markup + line.inline.filter { $0.intent.contains(.code) }.map(\.range)
        let excluded = baseExcluded + htmlTag.matches(in: line.raw, range: body).map(\.range)
        var result: [(NSRange, String)] = []
        for match in escape.matches(in: line.raw, range: body)
            where !overlaps(NSRange(location: match.range.location, length: 1), excluded) {
            result.append((NSRange(location: match.range.location, length: 1), ""))
        }
        let options = AttributedString.MarkdownParsingOptions(interpretedSyntax: .inlineOnlyPreservingWhitespace)
        for match in entity.matches(in: line.raw, range: body).prefix(128)
            where !overlaps(match.range, excluded) && !isEscaped(match.range.location, in: raw) {
            let original = raw.substring(with: match.range)
            guard let decoded = try? AttributedString(markdown: original, options: options) else { continue }
            let text = String(decoded.characters)
            if text != original { result.append((match.range, text)) }
        }
        if allowLineBreaks {
            for range in lineBreaks(in: line, excluding: markup) {
                result.append((range, "\u{2028}"))
            }
        }
        return result
    }

    private static func trimWeb(_ value: String) -> String {
        var text = value[...]
        var parentheses = text.reduce(into: 0) {
            if $1 == "(" { $0 += 1 }
            if $1 == ")" { $0 -= 1 }
        }
        let punctuation: Set<Character> = ["?", "!", ".", ",", ":", "*", "_", "~"]
        while let last = text.last {
            if last == ")", parentheses < 0 {
                parentheses += 1
            } else if last == ";",
                      let entity = text.lastIndex(of: "&"),
                      text[text.index(after: entity)..<text.index(before: text.endIndex)]
                          .allSatisfy({ $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "#") }) {
                text = text[..<entity]
                continue
            } else if !punctuation.contains(last) && last != ";" {
                break
            }
            text.removeLast()
        }
        return String(text)
    }

    private static func overlaps(_ range: NSRange, _ others: [NSRange]) -> Bool {
        others.contains { NSIntersectionRange(range, $0).length > 0 }
    }

    private static func isEscaped(_ offset: Int, in text: NSString) -> Bool {
        var start = offset
        while start > 0 && text.character(at: start - 1) == 92 { start -= 1 }
        return (offset - start) % 2 == 1
    }

    private static func regex(_ pattern: String, options: NSRegularExpression.Options = []) -> NSRegularExpression {
        try! NSRegularExpression(pattern: pattern, options: options)
    }
}
