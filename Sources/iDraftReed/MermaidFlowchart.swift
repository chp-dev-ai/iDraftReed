import Foundation

struct MermaidFlowchart: Equatable, Codable {
    enum Direction: String, CaseIterable, Codable {
        case td = "TD"
        case lr = "LR"
        case bt = "BT"
        case rl = "RL"
        case tb = "TB"

        var displayName: String {
            switch self {
            case .td, .tb: L10n.text("Top to Bottom")
            case .lr: L10n.text("Left to Right")
            case .bt: L10n.text("Bottom to Top")
            case .rl: L10n.text("Right to Left")
            }
        }

        static var menuCases: [Direction] { [.td, .lr, .bt, .rl] }
    }

    enum NodeShape: String, CaseIterable, Codable {
        case rect
        case rounded
        case stadium
        case subroutine
        case cylinder
        case circle
        case doubleCircle
        case diamond
        case hexagon
        case parallelogram
        case parallelogramAlt
        case trapezoid
        case trapezoidAlt

        var displayName: String {
            switch self {
            case .rect: L10n.text("Rectangle")
            case .rounded: L10n.text("Rounded")
            case .stadium: L10n.text("Stadium")
            case .subroutine: L10n.text("Subroutine")
            case .cylinder: L10n.text("Database")
            case .circle: L10n.text("Circle")
            case .doubleCircle: L10n.text("Double Circle")
            case .diamond: L10n.text("Diamond")
            case .hexagon: L10n.text("Hexagon")
            case .parallelogram: L10n.text("Parallelogram")
            case .parallelogramAlt: L10n.text("Parallelogram (Alt)")
            case .trapezoid: L10n.text("Trapezoid")
            case .trapezoidAlt: L10n.text("Trapezoid (Alt)")
            }
        }

        func format(label: String) -> String {
            let safe = MermaidFlowchart.escapeLabel(label)
            switch self {
            case .rect: return "[\"\(safe)\"]"
            case .rounded: return "(\"\(safe)\")"
            case .stadium: return "([\"\(safe)\"])"
            case .subroutine: return "[[\"\(safe)\"]]"
            case .cylinder: return "[(\"\(safe)\")]"
            case .circle: return "((\"\(safe)\"))"
            case .doubleCircle: return "(((\"\(safe)\")))"
            case .diamond: return "{\"\(safe)\"}"
            case .hexagon: return "{{\"\(safe)\"}}"
            case .parallelogram: return #"[/"\#(safe)"/]"#
            case .parallelogramAlt: return #"[\"\#(safe)"\]"#
            case .trapezoid: return #"[/"\#(safe)"\]"#
            case .trapezoidAlt: return #"[\"\#(safe)"/]"#
            }
        }
    }

    enum EdgeStyle: String, CaseIterable, Codable {
        case arrow
        case bidirectional
        case dotted
        case dottedOpen
        case thick
        case thickOpen
        case open
        case circle
        case cross

        var displayName: String {
            switch self {
            case .arrow: L10n.text("Arrow")
            case .bidirectional: L10n.text("Bidirectional")
            case .dotted: L10n.text("Dotted")
            case .dottedOpen: L10n.text("Dotted Line")
            case .thick: L10n.text("Thick")
            case .thickOpen: L10n.text("Thick Line")
            case .open: L10n.text("Line")
            case .circle: L10n.text("Circle Edge")
            case .cross: L10n.text("Cross Edge")
            }
        }

        func format(label: String?) -> String {
            let text = label?.trimmingCharacters(in: .whitespacesAndNewlines) ?? ""
            let escaped = MermaidFlowchart.escapeEdgeLabel(text)
            let token: String
            switch self {
            case .arrow: token = "-->"
            case .bidirectional: token = "<-->"
            case .dotted: token = "-.->"
            case .dottedOpen: token = "-.-"
            case .thick: token = "==>"
            case .thickOpen: token = "==="
            case .open: token = "---"
            case .circle: token = "o--o"
            case .cross: token = "x--x"
            }
            return escaped.isEmpty ? token : "\(token)|\"\(escaped)\"|"
        }
    }

    struct Subgraph: Equatable, Codable {
        var id: String
        var label: String
        var parentID: String?
        var direction: Direction? = nil
    }

    struct Node: Equatable, Codable {
        var id: String
        var label: String
        var shape: NodeShape
        var subgraphID: String? = nil
    }

    struct Edge: Equatable, Codable {
        var id: String
        var from: String
        var to: String
        var style: EdgeStyle
        var label: String
    }

    var keyword: String = "flowchart"
    var direction: Direction = .td
    var headerLines: [String] = []
    var subgraphs: [Subgraph] = []
    var nodes: [Node] = []
    var edges: [Edge] = []
    var preservedLines: [String] = []
    var hasTrailingNewline: Bool = true
    var hasComplexSyntax: Bool = false

    mutating func nextNodeID() -> String {
        let existing = Set(nodes.map(\.id))
        var index = 1
        while existing.contains("N\(index)") { index += 1 }
        return "N\(index)"
    }

    mutating func nextEdgeID() -> String {
        let existing = Set(edges.map(\.id))
        var index = 1
        while existing.contains("E\(index)") { index += 1 }
        return "E\(index)"
    }

    @discardableResult
    mutating func addNode(label: String = "Node", shape: NodeShape = .rect) -> Node {
        let node = Node(id: nextNodeID(), label: label, shape: shape)
        nodes.append(node)
        return node
    }

    @discardableResult
    mutating func addEdge(from: String, to: String, style: EdgeStyle = .arrow, label: String = "") -> Edge? {
        guard nodes.contains(where: { $0.id == from }),
              nodes.contains(where: { $0.id == to }),
              from != to else { return nil }
        let edge = Edge(id: nextEdgeID(), from: from, to: to, style: style, label: label)
        edges.append(edge)
        return edge
    }

    mutating func reconnectEdge(id: String, to newTarget: String) -> Bool {
        guard let index = edges.firstIndex(where: { $0.id == id }),
              nodes.contains(where: { $0.id == newTarget }),
              edges[index].from != newTarget else { return false }
        edges[index].to = newTarget
        return true
    }

    mutating func reconnectEdge(id: String, from newSource: String) -> Bool {
        guard let index = edges.firstIndex(where: { $0.id == id }),
              nodes.contains(where: { $0.id == newSource }),
              edges[index].to != newSource else { return false }
        edges[index].from = newSource
        return true
    }

    mutating func reverseEdge(id: String) -> Bool {
        guard let index = edges.firstIndex(where: { $0.id == id }) else { return false }
        let oldFrom = edges[index].from
        edges[index].from = edges[index].to
        edges[index].to = oldFrom
        return true
    }

    static func isValidNodeID(_ candidate: String) -> Bool {
        let trimmed = candidate.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty, trimmed == candidate else { return false }
        let reserved: Set<String> = ["end", "subgraph", "direction", "class", "classdef", "style", "linkstyle", "click"]
        if reserved.contains(trimmed.lowercased()) { return false }
        return trimmed.allSatisfy { $0.isASCII && ($0.isLetter || $0.isNumber || $0 == "_" || $0 == "-") }
            && !trimmed.hasPrefix("-")
            && !trimmed.hasSuffix("-")
    }

    mutating func renameNode(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID,
              Self.isValidNodeID(newID),
              let index = nodes.firstIndex(where: { $0.id == oldID }),
              !nodes.contains(where: { $0.id == newID }),
              !subgraphs.contains(where: { $0.id == newID }) else { return false }
        nodes[index].id = newID
        for edgeIndex in edges.indices {
            if edges[edgeIndex].from == oldID { edges[edgeIndex].from = newID }
            if edges[edgeIndex].to == oldID { edges[edgeIndex].to = newID }
        }
        return true
    }

    mutating func renameSubgraph(from oldID: String, to newID: String) -> Bool {
        guard oldID != newID,
              Self.isValidNodeID(newID),
              let index = subgraphs.firstIndex(where: { $0.id == oldID }),
              !subgraphs.contains(where: { $0.id == newID }),
              !nodes.contains(where: { $0.id == newID }) else { return false }
        subgraphs[index].id = newID
        for sgIndex in subgraphs.indices where subgraphs[sgIndex].parentID == oldID {
            subgraphs[sgIndex].parentID = newID
        }
        for nodeIndex in nodes.indices where nodes[nodeIndex].subgraphID == oldID {
            nodes[nodeIndex].subgraphID = newID
        }
        for edgeIndex in edges.indices {
            if edges[edgeIndex].from == oldID { edges[edgeIndex].from = newID }
            if edges[edgeIndex].to == oldID { edges[edgeIndex].to = newID }
        }
        return true
    }

    mutating func nextSubgraphID() -> String {
        let existing = Set(subgraphs.map(\.id)).union(nodes.map(\.id))
        var index = 1
        while existing.contains("SG\(index)") { index += 1 }
        return "SG\(index)"
    }

    @discardableResult
    mutating func addSubgraph(label: String = "Subgraph", parentID: String? = nil) -> Subgraph {
        let resolvedParent = (parentID != nil && subgraphs.contains(where: { $0.id == parentID })) ? parentID : nil
        let sg = Subgraph(id: nextSubgraphID(), label: label, parentID: resolvedParent, direction: nil)
        subgraphs.append(sg)
        return sg
    }

    mutating func removeSubgraph(id: String) -> Bool {
        guard let index = subgraphs.firstIndex(where: { $0.id == id }) else { return false }
        let parentID = subgraphs[index].parentID
        subgraphs.remove(at: index)
        for sgIndex in subgraphs.indices where subgraphs[sgIndex].parentID == id {
            subgraphs[sgIndex].parentID = parentID
        }
        for nodeIndex in nodes.indices where nodes[nodeIndex].subgraphID == id {
            nodes[nodeIndex].subgraphID = parentID
        }
        edges.removeAll { $0.from == id || $0.to == id }
        return true
    }

    mutating func moveNode(id: String, toSubgraph targetID: String?) -> Bool {
        guard let index = nodes.firstIndex(where: { $0.id == id }) else { return false }
        if let targetID, !subgraphs.contains(where: { $0.id == targetID }) { return false }
        nodes[index].subgraphID = targetID
        return true
    }

    mutating func removeNode(id: String) {
        nodes.removeAll { $0.id == id }
        edges.removeAll { $0.from == id || $0.to == id }
    }

    mutating func removeEdge(id: String) {
        edges.removeAll { $0.id == id }
    }

    func toMermaid() -> String {
        var lines: [String] = []
        lines.append(contentsOf: headerLines)
        lines.append("\(keyword) \(direction.rawValue)")

        let subgraphIDs = Set(subgraphs.map(\.id))

        func emitSubgraph(_ sg: Subgraph, indent: String) {
            let safeLabel = Self.escapeLabel(sg.label)
            lines.append("\(indent)subgraph \(sg.id)[\"\(safeLabel)\"]")
            let childIndent = indent + "    "
            if let sgDir = sg.direction {
                lines.append("\(childIndent)direction \(sgDir.rawValue)")
            }
            for childSG in subgraphs where childSG.parentID == sg.id {
                emitSubgraph(childSG, indent: childIndent)
            }
            for node in nodes where node.subgraphID == sg.id && !subgraphIDs.contains(node.id) {
                lines.append("\(childIndent)\(node.id)\(node.shape.format(label: node.label))")
            }
            lines.append("\(indent)end")
        }

        // Top-level nodes (skip IDs that belong to a subgraph header itself, e.g. `API` in edges).
        for node in nodes where (node.subgraphID == nil || !subgraphs.contains(where: { $0.id == node.subgraphID })) && !subgraphIDs.contains(node.id) {
            lines.append("    \(node.id)\(node.shape.format(label: node.label))")
        }
        // Top-level subgraphs (nested subgraphs are emitted recursively inside).
        for sg in subgraphs where sg.parentID == nil {
            emitSubgraph(sg, indent: "    ")
        }
        // Emit all edges after node/subgraph declarations so cross-boundary edges stay valid.
        for edge in edges {
            let connector = edge.style.format(label: edge.label)
            lines.append("    \(edge.from) \(connector) \(edge.to)")
        }
        for line in preservedLines {
            lines.append(line)
        }
        let body = lines.joined(separator: "\n")
        return hasTrailingNewline ? body + "\n" : body
    }

    func renderMermaid() -> String {
        // Same as toMermaid but guaranteed without trailing whitespace ambiguity.
        toMermaid()
    }

    static func canVisuallyEdit(_ source: String) -> Bool {
        parse(source) != nil
    }

    static func parse(_ source: String) -> MermaidFlowchart? {
        let hasTrailingNewline = source.hasSuffix("\n")
        let normalized = source.replacingOccurrences(of: "\r\n", with: "\n")
            .replacingOccurrences(of: "\r", with: "\n")
        let rawLines = normalized.components(separatedBy: "\n")

        var headerIndex: Int?
        var keyword = "flowchart"
        var direction: Direction = .td
        var leadingHeaderLines: [String] = []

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
                    leadingHeaderLines.append(contentsOf: rawLines[scanIndex...closeIdx])
                    scanIndex = closeIdx + 1
                    continue
                }
                return nil
            }
            if trimmed.hasPrefix("%%{") {
                if trimmed.contains("}%%") {
                    leadingHeaderLines.append(raw)
                    scanIndex += 1
                    continue
                }
                if let closeIdx = ((scanIndex + 1)..<rawLines.count).first(where: {
                    rawLines[$0].contains("}%%")
                }) {
                    leadingHeaderLines.append(contentsOf: rawLines[scanIndex...closeIdx])
                    scanIndex = closeIdx + 1
                    continue
                }
                return nil
            }
            if trimmed.hasPrefix("%%") {
                leadingHeaderLines.append(raw)
                scanIndex += 1
                continue
            }
            guard let header = parseHeader(trimmed) else { return nil }
            headerIndex = scanIndex
            keyword = header.keyword
            direction = header.direction
            break
        }
        guard let headerIndex else { return nil }

        var chart = MermaidFlowchart(
            keyword: keyword,
            direction: direction,
            headerLines: leadingHeaderLines,
            subgraphs: [],
            nodes: [],
            edges: [],
            preservedLines: [],
            hasTrailingNewline: hasTrailingNewline,
            hasComplexSyntax: false
        )
        var nodeIndexByID: [String: Int] = [:]
        var subgraphIDs: Set<String> = []
        var subgraphStack: [String] = []
        var edgeCounter = 1
        var anonymousSubgraphIndex = 1

        func upsertNode(_ parsed: Node, currentSubgraphID: String?) {
            // If an ID refers to an existing subgraph container (e.g. `API --> OA`), don't add it as a separate node.
            if subgraphIDs.contains(parsed.id) { return }
            let isExplicit = parsed.label != parsed.id || parsed.shape != .rect
            if let existing = nodeIndexByID[parsed.id] {
                if isExplicit {
                    chart.nodes[existing].label = parsed.label
                    chart.nodes[existing].shape = parsed.shape
                }
                if chart.nodes[existing].subgraphID == nil, let sg = currentSubgraphID {
                    chart.nodes[existing].subgraphID = sg
                }
            } else {
                var node = parsed
                node.subgraphID = currentSubgraphID
                nodeIndexByID[node.id] = chart.nodes.count
                chart.nodes.append(node)
            }
        }

        var bodyIndex = headerIndex + 1
        while bodyIndex < rawLines.count {
            let raw = rawLines[bodyIndex]
            bodyIndex += 1
            let trimmed = raw.trimmingCharacters(in: .whitespaces)
            if trimmed.isEmpty { continue }

            // Preserve comments (including multi-line %%{...}%% directives) and styling/interaction directives verbatim.
            if trimmed.hasPrefix("%%{") && !trimmed.contains("}%%") {
                chart.preservedLines.append(raw)
                while bodyIndex < rawLines.count {
                    let next = rawLines[bodyIndex]
                    bodyIndex += 1
                    chart.preservedLines.append(next)
                    if next.contains("}%%") { break }
                }
                continue
            }
            if trimmed.hasPrefix("%%") ||
                hasDirectivePrefix(trimmed, ["classDef", "class", "style", "linkStyle", "click", "accTitle", "accDescr"]) {
                chart.preservedLines.append(raw)
                continue
            }
            if trimmed.hasPrefix("subgraph ") || trimmed == "subgraph" {
                let spec = trimmed == "subgraph" ? "" : String(trimmed.dropFirst("subgraph ".count)).trimmingCharacters(in: .whitespaces)
                let sg: Subgraph
                if let parsedSG = parseSubgraphHeader(spec, parentID: subgraphStack.last, nextAnonymousID: {
                    let id = "SG\(anonymousSubgraphIndex)"
                    anonymousSubgraphIndex += 1
                    return id
                }) {
                    sg = parsedSG
                } else {
                    let fallbackID = "SG\(anonymousSubgraphIndex)"
                    anonymousSubgraphIndex += 1
                    sg = Subgraph(id: fallbackID, label: spec.isEmpty ? fallbackID : spec, parentID: subgraphStack.last)
                }
                chart.subgraphs.append(sg)
                subgraphIDs.insert(sg.id)
                // Remove any placeholder bare node created before this subgraph was declared.
                if let existingIdx = nodeIndexByID[sg.id] {
                    chart.nodes.remove(at: existingIdx)
                    nodeIndexByID.removeAll()
                    for (i, n) in chart.nodes.enumerated() { nodeIndexByID[n.id] = i }
                }
                subgraphStack.append(sg.id)
                continue
            }
            if trimmed == "end" && !subgraphStack.isEmpty {
                subgraphStack.removeLast()
                continue
            }
            if trimmed.hasPrefix("direction ") {
                let rawDir = String(trimmed.dropFirst("direction ".count))
                    .trimmingCharacters(in: CharacterSet.whitespaces.union(CharacterSet(charactersIn: ";")))
                    .uppercased()
                if let parsedDir = Direction(rawValue: rawDir) {
                    if let currentSG = subgraphStack.last,
                       let sgIdx = chart.subgraphs.firstIndex(where: { $0.id == currentSG }) {
                        chart.subgraphs[sgIdx].direction = parsedDir
                    } else {
                        chart.direction = parsedDir
                    }
                    continue
                }
                chart.hasComplexSyntax = true
                chart.preservedLines.append(raw)
                continue
            }

            let activeSubgraph = subgraphStack.last
            // Split statements separated by ';' when outside quotes.
            let statements = splitStatements(trimmed)
            for statement in statements {
                let s = statement.trimmingCharacters(in: .whitespaces)
                if s.isEmpty { continue }
                if let parsed = parseChain(s) {
                    for node in parsed.nodes {
                        upsertNode(node, currentSubgraphID: activeSubgraph)
                    }
                    for edge in parsed.edges {
                        let id = "E\(edgeCounter)"
                        edgeCounter += 1
                        chart.edges.append(Edge(id: id, from: edge.from, to: edge.to, style: edge.style, label: edge.label))
                    }
                } else {
                    chart.hasComplexSyntax = true
                    chart.preservedLines.append(s)
                }
            }
        }

        return chart
    }

    private static func parseSubgraphHeader(_ spec: String, parentID: String?, nextAnonymousID: () -> String) -> Subgraph? {
        guard !spec.isEmpty else {
            let id = nextAnonymousID()
            return Subgraph(id: id, label: id, parentID: parentID)
        }
        // Form: ID[Label] or ID["Label"]
        if let bracketStart = spec.firstIndex(of: "["), spec.hasSuffix("]") {
            let id = String(spec[..<bracketStart]).trimmingCharacters(in: .whitespaces)
            let labelStart = spec.index(after: bracketStart)
            let labelEnd = spec.index(before: spec.endIndex)
            let rawLabel = String(spec[labelStart..<labelEnd])
            let resolvedID = id.isEmpty ? nextAnonymousID() : id
            return Subgraph(id: resolvedID, label: unescapeLabel(rawLabel), parentID: parentID)
        }
        // Form: "Title"
        if spec.hasPrefix("\"") && spec.hasSuffix("\"") && spec.count >= 2 {
            let id = nextAnonymousID()
            return Subgraph(id: id, label: unescapeLabel(spec), parentID: parentID)
        }
        // Form: ID
        if isValidNodeID(spec) {
            return Subgraph(id: spec, label: spec, parentID: parentID)
        }
        let id = nextAnonymousID()
        return Subgraph(id: id, label: spec, parentID: parentID)
    }

    private static func hasDirectivePrefix(_ line: String, _ prefixes: [String]) -> Bool {
        for prefix in prefixes {
            if line == prefix || line.hasPrefix(prefix + " ") || line.hasPrefix(prefix + "\t") || line.hasPrefix(prefix + ":") {
                return true
            }
        }
        return false
    }

    private static func parseHeader(_ line: String) -> (keyword: String, direction: Direction)? {
        var cleaned = line
        if cleaned.hasSuffix(";") { cleaned.removeLast() }
        let parts = cleaned.split(whereSeparator: { $0.isWhitespace }).map(String.init)
        guard let first = parts.first?.lowercased(), first == "flowchart" || first == "graph" else { return nil }
        if parts.count == 1 {
            return (first, .td)
        }
        guard parts.count == 2, let dir = Direction(rawValue: parts[1].uppercased()) else { return nil }
        return (first, dir)
    }

    private static func splitStatements(_ line: String) -> [String] {
        var result: [String] = []
        var current = ""
        var inQuotes = false
        var escaped = false
        for ch in line {
            if escaped {
                current.append(ch)
                escaped = false
                continue
            }
            if ch == "\\" && inQuotes {
                current.append(ch)
                escaped = true
                continue
            }
            if ch == "\"" {
                inQuotes.toggle()
                current.append(ch)
                continue
            }
            if ch == ";" && !inQuotes {
                result.append(current)
                current = ""
                continue
            }
            current.append(ch)
        }
        if !current.isEmpty { result.append(current) }
        return result
    }

    private struct ParsedChain {
        var nodes: [Node]
        var edges: [(from: String, to: String, style: EdgeStyle, label: String)]
    }

    private static func parseChain(_ input: String) -> ParsedChain? {
        var scanner = Scanner(input)
        scanner.skipWhitespace()
        guard let firstNode = scanner.scanNode() else { return nil }
        var nodes: [Node] = [firstNode]
        var edges: [(from: String, to: String, style: EdgeStyle, label: String)] = []
        var previousID = firstNode.id

        while true {
            scanner.skipWhitespace()
            if scanner.isAtEnd { break }
            guard let connector = scanner.scanConnector() else { return nil }
            scanner.skipWhitespace()
            guard let nextNode = scanner.scanNode() else { return nil }
            nodes.append(nextNode)
            edges.append((from: previousID, to: nextNode.id, style: connector.style, label: connector.label))
            previousID = nextNode.id
        }
        return ParsedChain(nodes: nodes, edges: edges)
    }

    private struct Scanner {
        private let chars: [Character]
        private var index = 0

        init(_ string: String) {
            self.chars = Array(string)
        }

        var isAtEnd: Bool { index >= chars.count }

        mutating func skipWhitespace() {
            while index < chars.count && chars[index].isWhitespace {
                index += 1
            }
        }

        private func matches(_ token: String, at offset: Int = 0) -> Bool {
            let start = index + offset
            let tokenChars = Array(token)
            guard start + tokenChars.count <= chars.count else { return false }
            for i in 0..<tokenChars.count {
                if chars[start + i] != tokenChars[i] { return false }
            }
            return true
        }

        mutating func scanNode() -> Node? {
            skipWhitespace()
            let start = index
            while index < chars.count {
                let c = chars[index]
                if c.isLetter || c.isNumber || c == "_" || c == "-" {
                    // Stop before edge connectors such as -->, ---, -.->, -. text .->
                    if c == "-" && (matches("-->") || matches("---") || matches("-.") || matches("-- ")) {
                        break
                    }
                    index += 1
                } else {
                    break
                }
            }
            guard index > start else { return nil }
            let id = String(chars[start..<index])
            // Reject standalone '&' multi-node syntax so it is preserved verbatim.
            skipWhitespace()
            if !isAtEnd && chars[index] == "&" { return nil }

            // Check optional shape delimiter immediately after id (or after no whitespace).
            if matches("[/") || matches("[\\") {
                return scanSlashOrBackslashShape(id: id)
            }
            let shapePairs: [(open: String, close: String, shape: NodeShape)] = [
                ("(((", ")))", .doubleCircle),
                ("[(", ")]", .cylinder),
                ("([", "])", .stadium),
                ("[[", "]]", .subroutine),
                ("((", "))", .circle),
                ("{{", "}}", .hexagon),
                ("[", "]", .rect),
                ("(", ")", .rounded),
                ("{", "}", .diamond)
            ]
            for pair in shapePairs {
                if matches(pair.open) {
                    guard let rawLabel = scanDelimited(open: pair.open, close: pair.close) else { return nil }
                    let label = unescapeLabel(rawLabel)
                    return Node(id: id, label: label, shape: pair.shape)
                }
            }
            return Node(id: id, label: id, shape: .rect)
        }

        private mutating func scanSlashOrBackslashShape(id: String) -> Node? {
            let isSlashOpen = matches("[/")
            index += 2
            let start = index
            var inQuotes = false
            var escaped = false
            while index < chars.count {
                let c = chars[index]
                if escaped {
                    escaped = false
                    index += 1
                    continue
                }
                if c == "\\" && inQuotes {
                    escaped = true
                    index += 1
                    continue
                }
                if c == "\"" {
                    inQuotes.toggle()
                    index += 1
                    continue
                }
                if !inQuotes {
                    let isSlashClose = matches("/]")
                    let isBackslashClose = matches("\\]")
                    if isSlashClose || isBackslashClose {
                        let rawLabel = String(chars[start..<index])
                        index += 2
                        let shape: NodeShape = switch (isSlashOpen, isSlashClose) {
                        case (true, true): .parallelogram
                        case (true, false): .trapezoid
                        case (false, false): .parallelogramAlt
                        case (false, true): .trapezoidAlt
                        }
                        return Node(id: id, label: unescapeLabel(rawLabel), shape: shape)
                    }
                }
                index += 1
            }
            return nil
        }

        private mutating func scanDelimited(open: String, close: String) -> String? {
            let openCount = open.count
            let closeCount = close.count
            index += openCount
            let start = index
            var inQuotes = false
            var escaped = false
            while index < chars.count {
                let c = chars[index]
                if escaped {
                    escaped = false
                    index += 1
                    continue
                }
                if c == "\\" && inQuotes {
                    escaped = true
                    index += 1
                    continue
                }
                if c == "\"" {
                    inQuotes.toggle()
                    index += 1
                    continue
                }
                if !inQuotes && matches(close) {
                    let content = String(chars[start..<index])
                    index += closeCount
                    return content
                }
                index += 1
            }
            return nil
        }

        mutating func scanConnector() -> (style: EdgeStyle, label: String)? {
            // Arrow / line forms ordered longest first.
            let inlineStyles: [(token: String, style: EdgeStyle)] = [
                ("<-->", .bidirectional),
                ("o--o", .circle),
                ("x--x", .cross),
                ("-.->", .dotted),
                ("-.-", .dottedOpen),
                ("==>", .thick),
                ("===", .thickOpen),
                ("--->", .arrow),
                ("-->", .arrow),
                ("---", .open),
                ("->", .arrow)
            ]
            for item in inlineStyles {
                if matches(item.token) {
                    index += item.token.count
                    skipWhitespace()
                    if matches("|") {
                        guard let label = scanDelimited(open: "|", close: "|") else { return nil }
                        return (item.style, unescapeLabel(label))
                    }
                    return (item.style, "")
                }
            }

            // Text-inside-edge forms: -- text -->, -. text .->, == text ==>
            let textForms: [(open: String, close: String, style: EdgeStyle)] = [
                ("-.", ".->", .dotted),
                ("-.", ".-", .dottedOpen),
                ("==", "==>", .thick),
                ("==", "===", .thickOpen),
                ("--", "-->", .arrow),
                ("--", "---", .open)
            ]
            for form in textForms {
                if matches(form.open) {
                    let saved = index
                    index += form.open.count
                    let labelStart = index
                    var found = false
                    while index < chars.count {
                        if matches(form.close) {
                            let label = String(chars[labelStart..<index]).trimmingCharacters(in: .whitespaces)
                            index += form.close.count
                            found = true
                            return (form.style, unescapeLabel(label))
                        }
                        index += 1
                    }
                    if !found { index = saved }
                }
            }

            return nil
        }
    }

    static func escapeLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\\", with: "\\\\")
            .replacingOccurrences(of: "\"", with: "#quot;")
            .replacingOccurrences(of: "\r\n", with: "<br/>")
            .replacingOccurrences(of: "\n", with: "<br/>")
    }

    static func escapeEdgeLabel(_ raw: String) -> String {
        raw.replacingOccurrences(of: "\"", with: "#quot;")
            .replacingOccurrences(of: "|", with: "/")
            .replacingOccurrences(of: "\r\n", with: " ")
            .replacingOccurrences(of: "\n", with: " ")
    }

    private static func unescapeLabel(_ raw: String) -> String {
        var text = raw.trimmingCharacters(in: .whitespaces)
        if text.count >= 2 && text.hasPrefix("\"") && text.hasSuffix("\"") {
            text.removeFirst()
            text.removeLast()
        }
        return text
            .replacingOccurrences(of: "#quot;", with: "\"")
            .replacingOccurrences(of: "<br/>", with: "\n")
            .replacingOccurrences(of: "<br>", with: "\n")
            .replacingOccurrences(of: "\\\"", with: "\"")
            .replacingOccurrences(of: "\\\\", with: "\\")
    }
}
