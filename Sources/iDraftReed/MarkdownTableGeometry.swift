import AppKit

struct MarkdownTableGeometry {
    struct Fit {
        let columnEdges: [CGFloat]
        let padding: CGFloat

        var width: CGFloat { columnEdges.last ?? 0 }
    }

    struct RowLayout {
        let geometry: MarkdownTableGeometry
        let fit: Fit?
        let tabStops: [NSTextTab]

        init(columns: [MarkdownLiveLayout.TableColumn], size: CGFloat, availableWidth: CGFloat?,
             fillsWidth: Bool) {
            let geometry = MarkdownTableGeometry(columns: columns, size: size, filling: fillsWidth ? availableWidth : nil)
            self.geometry = geometry
            fit = geometry.fit(to: availableWidth)
            tabStops = geometry.tabs(for: columns)
        }
    }

    let unit: CGFloat
    let widths: [CGFloat]
    let starts: [CGFloat]
    let columnEdges: [CGFloat]

    init(columns: [MarkdownLiveLayout.TableColumn], size: CGFloat, filling width: CGFloat? = nil) {
        let unit = Self.unitWidth(at: size)
        self.unit = unit
        let naturalWidth = CGFloat(Self.widthUnits(for: columns)) * unit
        let extra = max(0, (width ?? 0) - naturalWidth) / CGFloat(max(1, columns.count))
        widths = columns.map { CGFloat($0.units) * unit + extra }
        var start = unit
        let starts = widths.map { width in
            defer { start += width + 3 * unit }
            return start
        }
        self.starts = starts
        if let lastStart = starts.last, let lastWidth = widths.last {
            columnEdges = [0] + starts.dropFirst().map { $0 - 1.5 * unit } + [lastStart + lastWidth + unit]
        } else {
            columnEdges = []
        }
    }

    private static let unitLock = NSLock()
    private static var cachedUnit: (size: CGFloat, width: CGFloat)?

    static func unitWidth(at size: CGFloat) -> CGFloat {
        unitLock.lock()
        if let cached = cachedUnit, cached.size == size {
            unitLock.unlock()
            return cached.width
        }
        unitLock.unlock()
        let font = NSFont.monospacedSystemFont(ofSize: size * 0.95, weight: .regular)
        let width = ("M" as NSString).size(withAttributes: [.font: font]).width
        unitLock.lock()
        cachedUnit = (size, width)
        unitLock.unlock()
        return width
    }

    static func widthUnits(for columns: [MarkdownLiveLayout.TableColumn]) -> Int {
        columns.isEmpty ? 0 : columns.reduce(2 + 3 * (columns.count - 1)) { $0 + $1.units }
    }

    func fit(to availableWidth: CGFloat?) -> Fit? {
        guard let availableWidth, let naturalWidth = columnEdges.last,
              availableWidth > 0, naturalWidth > availableWidth + 0.5 else { return nil }
        let count = CGFloat(widths.count)
        let padding = min(unit, availableWidth / (6 * count))
        let contentWidth = availableWidth - 2 * count * padding
        let minimum = min(4 * unit, contentWidth / (2 * count))
        let remaining = contentWidth - minimum * count
        // Distribute space above the minimum only to columns that need it.
        let demand = widths.map { max(0, $0 - minimum) }
        let totalDemand = demand.reduce(0, +)
        let scale = totalDemand > 0 ? min(1, remaining / totalDemand) : 0
        let surplus = max(0, remaining - totalDemand) / count
        var edges: [CGFloat] = [0]
        for width in demand {
            edges.append(edges[edges.count - 1] + 2 * padding + minimum + width * scale + surplus)
        }
        edges[edges.count - 1] = availableWidth
        return Fit(columnEdges: edges, padding: padding)
    }

    func tabs(for columns: [MarkdownLiveLayout.TableColumn]) -> [NSTextTab] {
        columns.indices.dropFirst().map { index in
            switch columns[index].alignment {
            case .left: NSTextTab(textAlignment: .left, location: starts[index])
            case .center: NSTextTab(textAlignment: .center, location: starts[index] + widths[index] / 2)
            case .right: NSTextTab(textAlignment: .right, location: starts[index] + widths[index])
            }
        }
    }
}
