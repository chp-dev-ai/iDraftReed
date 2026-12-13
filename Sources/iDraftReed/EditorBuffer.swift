import Foundation

/// An implicit treap of UTF-16 pieces. Splitting a piece keeps both slices
/// backed by the same immutable string. Public offsets must be scalar boundaries.
final class EditorBuffer {
    private final class Node {
        let text: NSString
        let range: NSRange
        let priority = UInt64.random(in: .min ... .max)
        var left: Node?
        var right: Node?
        var count: Int
        init(_ text: NSString, _ range: NSRange) {
            self.text = text
            self.range = range
            count = range.length
        }
        func update() { count = (left?.count ?? 0) + range.length + (right?.count ?? 0) }
    }

    private var root: Node?
    private var snapshot: String?
    var length: Int { root?.count ?? 0 }

    init(_ text: String = "") {
        if !text.isEmpty { root = Node(text as NSString, NSRange(location: 0, length: text.utf16.count)) }
        snapshot = text
    }

    private func join(_ lhs: Node?, _ rhs: Node?) -> Node? {
        guard let lhs else { return rhs }
        guard let rhs else { return lhs }
        if lhs.priority > rhs.priority {
            lhs.right = join(lhs.right, rhs)
            lhs.update()
            return lhs
        }
        rhs.left = join(lhs, rhs.left)
        rhs.update()
        return rhs
    }

    private func split(_ node: Node?, at index: Int) -> (Node?, Node?) {
        guard let node else { return (nil, nil) }
        let offset = index - (node.left?.count ?? 0)
        if offset <= 0 {
            let (a, b) = split(node.left, at: index)
            node.left = nil
            node.update()
            return (a, join(b, node))
        }
        if offset >= node.range.length {
            let (a, b) = split(node.right, at: offset - node.range.length)
            node.right = nil
            node.update()
            return (join(node, a), b)
        }
        let first = Node(node.text, NSRange(location: node.range.location, length: offset))
        let last = Node(node.text, NSRange(location: node.range.location + offset, length: node.range.length - offset))
        return (join(node.left, first), join(last, node.right))
    }

    var string: String {
        if let snapshot { return snapshot }
        let result = NSMutableString(capacity: length)
        func append(_ node: Node?) {
            guard let node else { return }
            append(node.left)
            result.append(node.text.substring(with: node.range))
            append(node.right)
        }
        append(root)
        let value = result as String
        snapshot = value
        return value
    }

    static func valid(_ range: NSRange, in source: NSString) -> Bool {
        guard range.location >= 0, range.location <= source.length,
              range.length >= 0, range.length <= source.length - range.location else { return false }
        return [range.location, NSMaxRange(range)].allSatisfy {
            $0 == source.length || !CFStringIsSurrogateLowCharacter(source.character(at: $0))
        }
    }

    @discardableResult
    func replace(_ range: NSRange, with text: String) -> Bool {
        guard Self.valid(range, in: string as NSString) else { return false }
        let (left, tail) = split(root, at: range.location)
        let (_, right) = split(tail, at: range.length)
        let middle = text.isEmpty ? nil : Node(text as NSString, NSRange(location: 0, length: text.utf16.count))
        root = join(join(left, middle), right)
        snapshot = nil
        return true
    }
}
