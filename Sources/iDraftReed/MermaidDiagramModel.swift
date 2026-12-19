import Foundation

enum MermaidDiagramKind: String, CaseIterable {
    case sequenceDiagram
    case stateDiagram
    case classDiagram
    case erDiagram
    case gantt
    case pie
    case gitGraph
    case journey
    case mindmap
    case timeline
    case quadrantChart
    case requirementDiagram
    case c4
    case sankey = "sankey-beta"
    case xychart = "xychart-beta"
    case block = "block-beta"
    case packet = "packet-beta"
    case kanban
    case architecture = "architecture-beta"
    case radar = "radar-beta"
    case treemap = "treemap-beta"
    case venn = "venn-beta"

    var displayName: String {
        switch self {
        case .sequenceDiagram: L10n.text("Sequence Diagram")
        case .stateDiagram: L10n.text("State Diagram")
        case .classDiagram: L10n.text("Class Diagram")
        case .erDiagram: L10n.text("ER Diagram")
        case .gantt: L10n.text("Gantt Chart")
        case .pie: L10n.text("Pie Chart")
        case .gitGraph: L10n.text("Git Graph")
        case .journey: L10n.text("User Journey")
        case .mindmap: L10n.text("Mindmap")
        case .timeline: L10n.text("Timeline")
        case .quadrantChart: L10n.text("Quadrant Chart")
        case .requirementDiagram: L10n.text("Requirement Diagram")
        case .c4: L10n.text("C4 Diagram")
        case .sankey: L10n.text("Sankey Diagram")
        case .xychart: L10n.text("XY Chart")
        case .block: L10n.text("Block Diagram")
        case .packet: L10n.text("Packet Diagram")
        case .kanban: L10n.text("Kanban Board")
        case .architecture: L10n.text("Architecture Diagram")
        case .radar: L10n.text("Radar Chart")
        case .treemap: L10n.text("Treemap")
        case .venn: L10n.text("Venn Diagram")
        }
    }

    static func detect(headerLine trimmed: String) -> MermaidDiagramKind? {
        let lower = trimmed.lowercased()
        if lower == "sequencediagram" || lower.hasPrefix("sequencediagram ") { return .sequenceDiagram }
        if lower == "statediagram" || lower == "statediagram-v2"
            || lower.hasPrefix("statediagram ") || lower.hasPrefix("statediagram-v2 ") { return .stateDiagram }
        if lower == "classdiagram" || lower.hasPrefix("classdiagram ") { return .classDiagram }
        if lower == "erdiagram" || lower.hasPrefix("erdiagram ") { return .erDiagram }
        if lower == "gantt" || lower.hasPrefix("gantt ") { return .gantt }
        if lower == "pie" || lower.hasPrefix("pie ") { return .pie }
        if lower == "gitgraph" || lower.hasPrefix("gitgraph ") || lower.hasPrefix("gitgraph:") { return .gitGraph }
        if lower == "journey" || lower.hasPrefix("journey ") { return .journey }
        if lower == "mindmap" || lower.hasPrefix("mindmap ") { return .mindmap }
        if lower == "timeline" || lower.hasPrefix("timeline ") { return .timeline }
        if lower == "quadrantchart" || lower.hasPrefix("quadrantchart ") { return .quadrantChart }
        if lower == "requirementdiagram" || lower.hasPrefix("requirementdiagram ") { return .requirementDiagram }
        for prefix in ["c4context", "c4container", "c4component", "c4dynamic", "c4deployment"] {
            if lower == prefix || lower.hasPrefix(prefix + " ") { return .c4 }
        }
        if lower == "sankey-beta" || lower.hasPrefix("sankey-beta ") { return .sankey }
        if lower == "xychart-beta" || lower.hasPrefix("xychart-beta ") { return .xychart }
        if lower == "block-beta" || lower.hasPrefix("block-beta ") { return .block }
        if lower == "packet-beta" || lower.hasPrefix("packet-beta ") { return .packet }
        if lower == "kanban" || lower.hasPrefix("kanban ") { return .kanban }
        if lower == "architecture-beta" || lower.hasPrefix("architecture-beta ") { return .architecture }
        if lower == "radar-beta" || lower.hasPrefix("radar-beta ") { return .radar }
        if lower == "treemap-beta" || lower.hasPrefix("treemap-beta ") { return .treemap }
        if lower == "venn-beta" || lower.hasPrefix("venn-beta ") { return .venn }
        return nil
    }
}

struct MermaidDiagramDocument: Equatable {
    enum Entry: Equatable {
        case participant(id: String, alias: String?, isActor: Bool, indent: String)
        case message(from: String, arrow: String, to: String, text: String, indent: String)
        case relation(from: String, connector: String, to: String, label: String, indent: String)
        case item(kind: String, key: String, value: String, extra: String, indent: String)
        case raw(String)

        var isEditable: Bool {
            if case .raw = self { return false }
            return true
        }

        var summaryTitle: String {
            switch self {
            case .participant(let id, let alias, let isActor, _):
                let prefix = isActor ? "actor" : "participant"
                if let alias, !alias.isEmpty { return "\(prefix): \(alias) (\(id))" }
                return "\(prefix): \(id)"
            case .message(let from, let arrow, let to, let text, _):
                return text.isEmpty ? "\(from) \(arrow) \(to)" : "\(from) \(arrow) \(to): \(text)"
            case .relation(let from, let connector, let to, let label, _):
                return label.isEmpty ? "\(from) \(connector) \(to)" : "\(from) \(connector) \(to): \(label)"
            case .item(let kind, let key, let value, let extra, _):
                let parts = [key, value, extra].filter { !$0.isEmpty }
                return parts.isEmpty ? kind : "[\(kind)] " + parts.joined(separator: " · ")
            case .raw(let line):
                return line.trimmingCharacters(in: .whitespaces)
            }
        }

        func render(for kind: MermaidDiagramKind) -> String {
            switch self {
            case .participant(let id, let alias, let isActor, let indent):
                let kw = isActor ? "actor" : "participant"
                if let alias, !alias.isEmpty {
                    return "\(indent)\(kw) \(id) as \(alias)"
                }
                return "\(indent)\(kw) \(id)"
            case .message(let from, let arrow, let to, let text, let indent):
                return "\(indent)\(from)\(arrow)\(to): \(text)"
            case .relation(let from, let connector, let to, let label, let indent):
                switch kind {
                case .stateDiagram:
                    return label.isEmpty ? "\(indent)\(from) \(connector) \(to)" : "\(indent)\(from) \(connector) \(to): \(label)"
                case .classDiagram, .erDiagram:
                    let sep = kind == .erDiagram ? " : " : " : "
                    return label.isEmpty ? "\(indent)\(from) \(connector) \(to)" : "\(indent)\(from) \(connector) \(to)\(sep)\(label)"
                default:
                    return label.isEmpty ? "\(indent)\(from) \(connector) \(to)" : "\(indent)\(from) \(connector) \(to): \(label)"
                }
            case .item(let itemKind, let key, let value, let extra, let indent):
                switch kind {
                case .pie:
                    let safeKey = key.replacingOccurrences(of: "\"", with: "'")
                    return "\(indent)\"\(safeKey)\" : \(value)"
                case .gantt:
                    if itemKind == "Section" { return "\(indent)section \(key)" }
                    return "\(indent)\(key) : \(value)"
                case .journey:
                    if itemKind == "Section" { return "\(indent)section \(key)" }
                    let tail = extra.isEmpty ? value : "\(value): \(extra)"
                    return "\(indent)\(key): \(tail)"
                case .timeline:
                    if itemKind == "Section" { return "\(indent)section \(key)" }
                    return value.isEmpty ? "\(indent)\(key)" : "\(indent)\(key) : \(value)"
                case .quadrantChart:
                    return "\(indent)\(key): \(value)"
                case .sankey:
                    return "\(key),\(value),\(extra)"
                case .packet:
                    let safeVal = value.replacingOccurrences(of: "\"", with: "'")
                    return "\(indent)\(key): \"\(safeVal)\""
                case .mindmap, .treemap:
                    if kind == .treemap, !value.isEmpty {
                        let safeKey = key.replacingOccurrences(of: "\"", with: "'")
                        return "\(indent)\"\(safeKey)\": \(value)"
                    }
                    return "\(indent)\(key)"
                case .kanban:
                    if itemKind == "Column" { return "\(indent)\(key)" }
                    return "\(indent)\(key)"
                default:
                    if value.isEmpty { return "\(indent)\(key)" }
                    return "\(indent)\(key): \(value)"
                }
            case .raw(let line):
                return line
            }
        }
    }

    var kind: MermaidDiagramKind
    var leadingLines: [String]
    var headerLine: String
    var entries: [Entry]
    var hasTrailingNewline: Bool

    static func canVisuallyEdit(_ source: String) -> Bool {
        parse(source) != nil
    }

    static func parse(_ source: String) -> MermaidDiagramDocument? {
        let hasTrailingNewline = source.hasSuffix("\n")
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var leadingLines: [String] = []
        var headerIndex: Int?
        var detectedKind: MermaidDiagramKind?
        var scanIndex = 0

        while scanIndex < rawLines.count {
            let raw = rawLines[scanIndex]
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty {
                scanIndex += 1
                continue
            }
            if trimmed == "---" {
                if let closeIdx = ((scanIndex + 1)..<rawLines.count).first(where: {
                    rawLines[$0].trimmingCharacters(in: .whitespaces) == "---"
                }) {
                    leadingLines.append(contentsOf: rawLines[scanIndex...closeIdx])
                    scanIndex = closeIdx + 1
                    continue
                }
                return nil
            }
            if trimmed.hasPrefix("%%{") {
                if trimmed.contains("}%%") {
                    leadingLines.append(raw)
                    scanIndex += 1
                    continue
                }
                if let closeIdx = ((scanIndex + 1)..<rawLines.count).first(where: {
                    rawLines[$0].contains("}%%")
                }) {
                    leadingLines.append(contentsOf: rawLines[scanIndex...closeIdx])
                    scanIndex = closeIdx + 1
                    continue
                }
                return nil
            }
            if trimmed.hasPrefix("%%") {
                leadingLines.append(raw)
                scanIndex += 1
                continue
            }
            guard let kind = MermaidDiagramKind.detect(headerLine: trimmed) else { return nil }
            headerIndex = scanIndex
            detectedKind = kind
            break
        }

        guard let headerIndex, let kind = detectedKind else { return nil }
        let headerLine = rawLines[headerIndex]
        var entries: [Entry] = []

        for raw in rawLines.dropFirst(headerIndex + 1) {
            if raw.trimmingCharacters(in: .whitespaces).isEmpty { continue }
            entries.append(parseEntry(raw, kind: kind))
        }

        return MermaidDiagramDocument(
            kind: kind,
            leadingLines: leadingLines,
            headerLine: headerLine,
            entries: entries,
            hasTrailingNewline: hasTrailingNewline
        )
    }

    func toMermaid() -> String {
        var lines: [String] = []
        lines.append(contentsOf: leadingLines)
        lines.append(headerLine)
        for entry in entries {
            lines.append(entry.render(for: kind))
        }
        let body = lines.joined(separator: "\n")
        return hasTrailingNewline ? body + "\n" : body
    }

    func sequenceParticipants() -> [String] {
        var seen: Set<String> = []
        var result: [String] = []
        func appendUnique(_ name: String) {
            let trimmed = name.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, seen.insert(trimmed).inserted else { return }
            result.append(trimmed)
        }
        for entry in entries {
            switch entry {
            case .participant(let id, _, _, _):
                appendUnique(id)
            case .message(let from, _, let to, _, _):
                appendUnique(from)
                appendUnique(to)
            default:
                break
            }
        }
        return result
    }

    mutating func addDefaultEntry() -> Int {
        let indent = "    "
        let newEntry: Entry
        switch kind {
        case .sequenceDiagram:
            let participants = sequenceParticipants()
            let from = participants.first ?? "A"
            let to = participants.dropFirst().first ?? (from == "A" ? "B" : from)
            newEntry = .message(from: from, arrow: "->>", to: to, text: "Message", indent: indent)
        case .stateDiagram:
            newEntry = .relation(from: "State1", connector: "-->", to: "State2", label: "event", indent: indent)
        case .classDiagram:
            newEntry = .relation(from: "ClassA", connector: "-->", to: "ClassB", label: "uses", indent: indent)
        case .erDiagram:
            newEntry = .relation(from: "ENTITY_A", connector: "||--o{", to: "ENTITY_B", label: "has", indent: indent)
        case .pie:
            newEntry = .item(kind: "Slice", key: "Item", value: "25", extra: "", indent: indent)
        case .gantt:
            newEntry = .item(kind: "Task", key: "New Task", value: "2026-01-01, 3d", extra: "", indent: indent)
        case .journey:
            newEntry = .item(kind: "Task", key: "New Step", value: "5", extra: "User", indent: indent)
        case .timeline:
            newEntry = .item(kind: "Period", key: "2026", value: "Milestone", extra: "", indent: indent)
        case .quadrantChart:
            newEntry = .item(kind: "Point", key: "Item", value: "[0.5, 0.5]", extra: "", indent: indent)
        case .sankey:
            newEntry = .item(kind: "Flow", key: "Source", value: "Target", extra: "10", indent: "")
        case .packet:
            newEntry = .item(kind: "Field", key: "0-7", value: "Header", extra: "", indent: indent)
        case .mindmap, .treemap:
            newEntry = .item(kind: "Node", key: "New Item", value: kind == .treemap ? "10" : "", extra: "", indent: indent + indent)
        case .kanban:
            newEntry = .item(kind: "Card", key: "New Task", value: "", extra: "", indent: indent + indent)
        default:
            newEntry = .item(kind: "Item", key: "New Item", value: "", extra: "", indent: indent)
        }
        entries.append(newEntry)
        return entries.count - 1
    }

    // MARK: - Line Parsers

    private static let sequenceArrows = [
        "<<-->>", "<<->>",
        "-->>+", "-->>-", "-->>",
        "->>+", "->>-", "->>",
        "-->+", "-->-", "-->",
        "->+", "->-", "->",
        "--x", "-x", "--)", "-)"
    ]

    private static let stateConnectors = ["-->"]
    private static let classConnectors = ["<|--", "--|>", "*--", "--*", "o--", "--o", "<-->", "-->", "..>", "<..", "--", ".."]
    private static let erConnectors = [
        "||--o{", "}o--||", "||--|{", "}|--||", "||--||", "|o--o|", "}o--o{", "}|--|{",
        "||..o{", "}o..||", "||..|{", "}|..||", "|o..o|"
    ]

    private static func parseEntry(_ raw: String, kind: MermaidDiagramKind) -> Entry {
        let indent = String(raw.prefix(while: { $0 == " " || $0 == "\t" }))
        let trimmed = raw.trimmingCharacters(in: .whitespaces)
        if trimmed.hasPrefix("%%") { return .raw(raw) }

        switch kind {
        case .sequenceDiagram:
            if trimmed.hasPrefix("participant ") || trimmed.hasPrefix("actor ") {
                let isActor = trimmed.hasPrefix("actor ")
                let rest = String(trimmed.dropFirst(isActor ? 6 : 12)).trimmingCharacters(in: .whitespaces)
                if let asRange = rest.range(of: " as ") {
                    let id = String(rest[..<asRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                    let alias = String(rest[asRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                    return .participant(id: id, alias: alias, isActor: isActor, indent: indent)
                }
                return .participant(id: rest, alias: nil, isActor: isActor, indent: indent)
            }
            if let msg = parseSequenceMessage(trimmed, indent: indent) { return msg }
            return .raw(raw)

        case .stateDiagram:
            if let rel = parseRelation(trimmed, connectors: stateConnectors, indent: indent) { return rel }
            return .raw(raw)

        case .classDiagram:
            if let rel = parseRelation(trimmed, connectors: classConnectors, indent: indent) { return rel }
            return .raw(raw)

        case .erDiagram:
            if let rel = parseRelation(trimmed, connectors: erConnectors, indent: indent) { return rel }
            return .raw(raw)

        case .pie:
            if trimmed.hasPrefix("\""), let colon = trimmed.firstIndex(of: ":") {
                let left = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let key = left.trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return .item(kind: "Slice", key: key, value: val, extra: "", indent: indent)
            }
            return .raw(raw)

        case .gantt:
            if trimmed.hasPrefix("section ") {
                return .item(kind: "Section", key: String(trimmed.dropFirst(8)).trimmingCharacters(in: .whitespaces), value: "", extra: "", indent: indent)
            }
            if let colon = trimmed.firstIndex(of: ":"), !trimmed.hasPrefix("title "), !trimmed.hasPrefix("dateFormat "), !trimmed.hasPrefix("axisFormat "), !trimmed.hasPrefix("excludes ") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return .item(kind: "Task", key: key, value: val, extra: "", indent: indent)
            }
            return .raw(raw)

        case .journey:
            if trimmed.hasPrefix("section ") {
                return .item(kind: "Section", key: String(trimmed.dropFirst(8)).trimmingCharacters(in: .whitespaces), value: "", extra: "", indent: indent)
            }
            if !trimmed.hasPrefix("title "), let firstColon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<firstColon].trimmingCharacters(in: .whitespaces)
                let rest = String(trimmed[trimmed.index(after: firstColon)...])
                if let secondColon = rest.firstIndex(of: ":") {
                    let score = rest[..<secondColon].trimmingCharacters(in: .whitespaces)
                    let actors = rest[rest.index(after: secondColon)...].trimmingCharacters(in: .whitespaces)
                    return .item(kind: "Task", key: key, value: score, extra: actors, indent: indent)
                }
                return .item(kind: "Task", key: key, value: rest.trimmingCharacters(in: .whitespaces), extra: "", indent: indent)
            }
            return .raw(raw)

        case .timeline:
            if trimmed.hasPrefix("section ") {
                return .item(kind: "Section", key: String(trimmed.dropFirst(8)).trimmingCharacters(in: .whitespaces), value: "", extra: "", indent: indent)
            }
            if !trimmed.hasPrefix("title "), let colon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return .item(kind: "Period", key: key, value: val, extra: "", indent: indent)
            }
            return .raw(raw)

        case .quadrantChart:
            if let colon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if val.hasPrefix("[") && val.hasSuffix("]") {
                    return .item(kind: "Point", key: key, value: val, extra: "", indent: indent)
                }
            }
            return .raw(raw)

        case .sankey:
            let parts = trimmed.split(separator: ",", maxSplits: 2, omittingEmptySubsequences: false).map { String($0).trimmingCharacters(in: .whitespaces) }
            if parts.count == 3 {
                return .item(kind: "Flow", key: parts[0], value: parts[1], extra: parts[2], indent: "")
            }
            return .raw(raw)

        case .packet:
            if let colon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                return .item(kind: "Field", key: key, value: val, extra: "", indent: indent)
            }
            return .raw(raw)

        case .mindmap:
            return .item(kind: "Node", key: trimmed, value: "", extra: "", indent: indent)

        case .treemap:
            if let colon = trimmed.firstIndex(of: ":") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces).trimmingCharacters(in: CharacterSet(charactersIn: "\""))
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                return .item(kind: "Node", key: key, value: val, extra: "", indent: indent)
            }
            return .item(kind: "Node", key: trimmed.trimmingCharacters(in: CharacterSet(charactersIn: "\"")), value: "", extra: "", indent: indent)

        case .kanban:
            let isColumn = indent.count <= 4 && !trimmed.hasPrefix("id")
            return .item(kind: isColumn ? "Column" : "Card", key: trimmed, value: "", extra: "", indent: indent)

        default:
            if let colon = trimmed.firstIndex(of: ":"), !trimmed.hasPrefix("http") {
                let key = trimmed[..<colon].trimmingCharacters(in: .whitespaces)
                let val = trimmed[trimmed.index(after: colon)...].trimmingCharacters(in: .whitespaces)
                if !key.isEmpty && !key.contains("{") {
                    return .item(kind: "Item", key: key, value: val, extra: "", indent: indent)
                }
            }
            return .raw(raw)
        }
    }

    private static func parseSequenceMessage(_ trimmed: String, indent: String) -> Entry? {
        guard let colon = trimmed.firstIndex(of: ":") else { return nil }
        let head = String(trimmed[..<colon])
        let text = String(trimmed[trimmed.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
        for arrow in sequenceArrows {
            if let arrowRange = head.range(of: arrow) {
                let from = String(head[..<arrowRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let to = String(head[arrowRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                if !from.isEmpty && !to.isEmpty {
                    return .message(from: from, arrow: arrow, to: to, text: text, indent: indent)
                }
            }
        }
        return nil
    }

    private static func parseRelation(_ trimmed: String, connectors: [String], indent: String) -> Entry? {
        for connector in connectors {
            if let connRange = trimmed.range(of: connector) {
                let from = String(trimmed[..<connRange.lowerBound]).trimmingCharacters(in: .whitespaces)
                let tail = String(trimmed[connRange.upperBound...]).trimmingCharacters(in: .whitespaces)
                guard !from.isEmpty, !tail.isEmpty else { continue }
                if let colon = tail.firstIndex(of: ":") {
                    let to = String(tail[..<colon]).trimmingCharacters(in: .whitespaces)
                    let label = String(tail[tail.index(after: colon)...]).trimmingCharacters(in: .whitespaces)
                    if !to.isEmpty {
                        return .relation(from: from, connector: connector, to: to, label: label, indent: indent)
                    }
                } else {
                    return .relation(from: from, connector: connector, to: tail, label: "", indent: indent)
                }
            }
        }
        return nil
    }
}
