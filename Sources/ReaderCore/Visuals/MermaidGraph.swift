import Foundation

/// A supported subset of Mermaid flowcharts: `flowchart LR|TD`, nodes `A[label]` `A(label)` `A{label}`,
/// edges `-->`, `-- text -->`, `-->|text|`, chains (`A --> B --> C`), `;` or newline between statements.
/// Anything else makes `parse` return nil, and the app shows the source with a short note.
public struct MermaidGraph: Sendable, Equatable {
    public enum Direction: Sendable, Equatable { case leftToRight, topDown }
    public enum Shape: Sendable, Equatable { case rect, rounded, diamond }

    public struct Node: Sendable, Equatable {
        public var id: String
        public var label: String
        public var shape: Shape
    }

    public struct Edge: Sendable, Equatable {
        public var from: String
        public var to: String
        public var label: String?
    }

    public var direction: Direction
    public var nodes: [Node]
    public var edges: [Edge]

    public static let maxNodes = 40

    public static func parse(_ source: String) -> MermaidGraph? {
        var statements: [String] = []
        for raw in source.components(separatedBy: "\n") {
            var line = raw.trimmingCharacters(in: .whitespacesAndNewlines)
            if let c = line.range(of: "%%") { line = String(line[..<c.lowerBound]).trimmingCharacters(in: .whitespaces) }
            if line.isEmpty { continue }
            for part in splitStatements(line) where !part.isEmpty { statements.append(part) }
        }
        guard let header = statements.first else { return nil }
        let words = header.split(separator: " ").map(String.init)
        guard words.count == 2, ["flowchart", "graph"].contains(words[0].lowercased()) else { return nil }
        let direction: Direction
        switch words[1].uppercased() {
        case "LR": direction = .leftToRight
        case "TD", "TB": direction = .topDown
        default: return nil
        }

        var order: [String] = []
        var nodes: [String: Node] = [:]
        var edges: [Edge] = []

        func register(_ n: Node, explicit: Bool) {
            if nodes[n.id] == nil { order.append(n.id); nodes[n.id] = n }
            else if explicit { nodes[n.id] = n }
        }

        for statement in statements.dropFirst() {
            var scanner = Scanner(Array(statement))
            guard var current = scanner.node() else { return nil }
            register(current.node, explicit: current.explicit)
            while true {
                scanner.skipSpaces()
                if scanner.atEnd { break }
                guard let edge = scanner.edge(), let next = scanner.node() else { return nil }
                register(next.node, explicit: next.explicit)
                edges.append(Edge(from: current.node.id, to: next.node.id, label: edge))
                current = next
            }
        }
        guard !order.isEmpty, order.count <= maxNodes else { return nil }
        return MermaidGraph(direction: direction, nodes: order.compactMap { nodes[$0] }, edges: edges)
    }

    /// Splits on `;` outside brackets and quotes.
    private static func splitStatements(_ line: String) -> [String] {
        var out: [String] = [], cur = ""
        var depth = 0, quoted = false
        for c in line {
            if c == "\"" { quoted.toggle() }
            if !quoted {
                if "[({".contains(c) { depth += 1 } else if "])}".contains(c) { depth = max(0, depth - 1) }
                if c == ";", depth == 0 { out.append(cur.trimmingCharacters(in: .whitespaces)); cur = ""; continue }
            }
            cur.append(c)
        }
        out.append(cur.trimmingCharacters(in: .whitespaces))
        return out
    }

    /// Layers for drawing: each node's layer is its longest path from a start node (back edges of a cycle
    /// are ignored), and nodes inside a layer are ordered by the average position of their predecessors.
    public func layers() -> [[String]] {
        let ids = nodes.map(\.id)
        // Drop back edges found by a depth-first walk, so cycles still get a layering.
        var state: [String: Int] = [:]
        var kept: [Edge] = []
        func visit(_ id: String) {
            state[id] = 1
            for e in edges where e.from == id {
                if e.from == e.to { continue }
                switch state[e.to] ?? 0 {
                case 0: kept.append(e); visit(e.to)
                case 1: break
                default: kept.append(e)
                }
            }
            state[id] = 2
        }
        let hasIncoming = Set(edges.filter { $0.from != $0.to }.map(\.to))
        for id in ids where !hasIncoming.contains(id) { if state[id] == nil { visit(id) } }
        for id in ids where state[id] == nil { visit(id) }

        var layer: [String: Int] = [:]
        func depth(_ id: String) -> Int {
            if let l = layer[id] { return l }
            var best = 0
            for e in kept where e.to == id { best = max(best, depth(e.from) + 1) }
            layer[id] = best
            return best
        }
        for id in ids { _ = depth(id) }

        var result = [[String]](repeating: [], count: (layer.values.max() ?? 0) + 1)
        for id in ids { result[layer[id] ?? 0].append(id) }
        var position: [String: Double] = [:]
        for (i, id) in result[0].enumerated() { position[id] = Double(i) }
        for l in result.indices.dropFirst() {
            let score: [String: Double] = Dictionary(uniqueKeysWithValues: result[l].enumerated().map { index, id in
                let preds = kept.filter { $0.to == id }.compactMap { position[$0.from] }
                return (id, preds.isEmpty ? Double(index) : preds.reduce(0, +) / Double(preds.count))
            })
            result[l].sort { (score[$0] ?? 0) < (score[$1] ?? 0) }
            for (i, id) in result[l].enumerated() { position[id] = Double(i) }
        }
        return result
    }

    // MARK: scanning one statement

    private struct Scanner {
        let chars: [Character]
        var i = 0
        init(_ chars: [Character]) { self.chars = chars }
        var atEnd: Bool { i >= chars.count }

        mutating func skipSpaces() { while i < chars.count, chars[i] == " " || chars[i] == "\t" { i += 1 } }

        func has(_ s: String) -> Bool {
            let t = Array(s)
            return i + t.count <= chars.count && Array(chars[i..<(i + t.count)]) == t
        }

        mutating func node() -> (node: Node, explicit: Bool)? {
            skipSpaces()
            let start = i
            while i < chars.count, chars[i].isLetter || chars[i].isNumber || chars[i] == "_" { i += 1 }
            guard i > start else { return nil }
            let id = String(chars[start..<i])
            let shape: Shape, close: Character
            switch i < chars.count ? chars[i] : " " {
            case "[": shape = .rect; close = "]"
            case "(": shape = .rounded; close = ")"
            case "{": shape = .diamond; close = "}"
            default: return (Node(id: id, label: id, shape: .rect), false)
            }
            i += 1
            var label = ""
            var quoted = false
            while i < chars.count {
                let c = chars[i]
                if c == "\"" { quoted.toggle(); i += 1; continue }
                if c == close, !quoted { break }
                label.append(c); i += 1
            }
            guard i < chars.count else { return nil } // unclosed bracket
            i += 1
            // Doubled brackets ("((x))", "[[x]]") and other exotic shapes are not supported.
            if let f = label.first, "([{/\\>".contains(f) { return nil }
            label = label.trimmingCharacters(in: .whitespaces)
            guard !label.isEmpty else { return nil }
            return (Node(id: id, label: label, shape: shape), true)
        }

        /// `-->`, `-->|text|`, `-- text -->`. Returns the label (nil when none); the outer optional is failure.
        mutating func edge() -> String?? {
            skipSpaces()
            if has("-->") {
                i += 3
                skipSpaces()
                if i < chars.count, chars[i] == "|" {
                    i += 1
                    let start = i
                    while i < chars.count, chars[i] != "|" { i += 1 }
                    guard i < chars.count else { return nil }
                    let text = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
                    i += 1
                    return .some(text.isEmpty ? nil : text)
                }
                return .some(nil)
            }
            if has("--"), i + 2 < chars.count, chars[i + 2] == " " {
                i += 2
                let start = i
                while i < chars.count, !has("-->") { i += 1 }
                guard i < chars.count else { return nil }
                let text = String(chars[start..<i]).trimmingCharacters(in: .whitespaces)
                i += 3
                return .some(text.isEmpty ? nil : text)
            }
            return nil
        }
    }
}
