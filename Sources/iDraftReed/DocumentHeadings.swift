import Foundation

enum DocumentHeadings {
    struct Heading: Equatable {
        let level: Int
        var title: String
        let offset: Int
    }

    static func offset(for fragment: String, in source: String) -> Int? {
        offset(for: fragment, in: read(source))
    }

    static func offset(for fragment: String, in headings: [Heading]) -> Int? {
        let target = fragment.precomposedStringWithCanonicalMapping.lowercased()
        var used: Set<String> = []
        var suffixes: [String: Int] = [:]
        for heading in headings {
            let base = slug(heading.title)
            guard !base.isEmpty else { continue }
            var name = base
            var suffix = suffixes[base, default: 0]
            while !used.insert(name).inserted {
                suffix += 1
                name = "\(base)-\(suffix)"
            }
            suffixes[base] = suffix
            if target == name || target == heading.title.precomposedStringWithCanonicalMapping.lowercased() {
                return heading.offset
            }
        }
        return nil
    }

    private static func slug(_ title: String) -> String {
        let scalars = title.precomposedStringWithCanonicalMapping.lowercased().unicodeScalars
        var slug = ""
        for scalar in scalars {
            if CharacterSet.whitespaces.contains(scalar) { slug.append("-") }
            else if CharacterSet.alphanumerics.contains(scalar) || CharacterSet.nonBaseCharacters.contains(scalar) ||
                    scalar == "-" || scalar == "_" { slug.unicodeScalars.append(scalar) }
        }
        return slug
    }

    static func read(_ input: String) -> [Heading] {
        var source = input
        source.makeContiguousUTF8()
        let options = AttributedString.MarkdownParsingOptions(appliesSourcePositionAttributes: true)
        guard let parsed = try? AttributedString(markdown: source, options: options) else { return [] }
        return read(source, parsed: parsed)
    }

    static func read(_ source: String, parsed: AttributedString,
                     sourcePosition: (AttributedString.MarkdownSourcePosition) -> AttributedString.MarkdownSourcePosition = { $0 }) -> [Heading] {
        var headings: [Heading] = []
        var lastIdentity: Int?
        for run in parsed.runs {
            guard let component = run.presentationIntent?.components.first(where: {
                if case .header = $0.kind { return true }
                return false
            }), case let .header(level) = component.kind,
               let position = run.markdownSourcePosition, let range = Range(sourcePosition(position), in: source) else { continue }
            let title = String(parsed[run.range].characters)
            if component.identity == lastIdentity, !headings.isEmpty {
                headings[headings.count - 1].title += title
            } else {
                headings.append(Heading(level: level, title: title, offset: NSRange(range, in: source).location))
                lastIdentity = component.identity
            }
        }
        return headings
    }
}
