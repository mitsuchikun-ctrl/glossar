import Compression
import Foundation

/// Fixes Chinese text that Core Graphics writes as Kangxi radicals.
///
/// Many CJK fonts on the Mac (Songti, PingFang, Kaiti, …) draw 二 (U+4E8C) and ⼆ (U+2F06, KANGXI RADICAL TWO) with
/// the same glyph, and the PDF's ToUnicode map then names the radical. Copy, search and the AI then see "第⼆章"
/// instead of "第二章" (or "装⻋" for "装车" with the CJK Radicals Supplement). Real radicals almost never occur in
/// running text, so every radical in a ToUnicode destination is mapped to its unified ideograph (`ideograph(for:)`).
/// Only classic-xref PDFs are rewritten (what PDFKit's `dataRepresentation()` writes); anything else comes back unchanged.
public enum PDFToUnicodeRepair {
    public static func repaired(_ data: Data) -> Data {
        // Read the PDF in place: the only full-size copy made is the output, and only when something changed.
        data.withUnsafeBytes { raw in repaired(raw.bindMemory(to: UInt8.self)) ?? data }
    }

    private static func repaired(_ bytes: Bytes) -> Data? {
        guard let xref = XRef(bytes) else { return nil }

        // ToUnicode streams, by object number.
        let tu = toUnicodeObjects(in: bytes)
        var edits: [(range: Range<Int>, replacement: [UInt8])] = []
        for number in tu.sorted() {
            guard let offset = xref.offsets[number], let edit = repairedStream(at: offset, in: bytes, xref: xref) else { continue }
            edits.append(edit)
        }
        guard !edits.isEmpty else { return nil }
        edits.sort { $0.range.lowerBound < $1.range.lowerBound }

        // New body + shifted offsets.
        var out = Data()
        out.reserveCapacity(bytes.count)
        func append(_ range: Range<Int>) { out.append(Bytes(rebasing: bytes[range])) }
        var cursor = 0
        var shifts: [(at: Int, delta: Int)] = []
        for edit in edits {
            guard edit.range.lowerBound >= cursor, edit.range.upperBound <= xref.start else { return nil }
            append(cursor..<edit.range.lowerBound)
            out.append(contentsOf: edit.replacement)
            cursor = edit.range.upperBound
            shifts.append((edit.range.lowerBound, edit.replacement.count - edit.range.count))
        }
        append(cursor..<xref.start)
        // Running totals, so each xref entry is a binary search instead of a scan.
        var totals: [Int] = []
        var sum = 0
        for shift in shifts { sum += shift.delta; totals.append(sum) }
        func shifted(_ offset: Int) -> Int {
            var lo = 0, hi = shifts.count  // count of edits starting before `offset`
            while lo < hi {
                let mid = (lo + hi) / 2
                if shifts[mid].at < offset { lo = mid + 1 } else { hi = mid }
            }
            return lo == 0 ? offset : offset + totals[lo - 1]
        }

        let newStart = out.count
        var table = "xref\n"
        for section in xref.sections {
            table += "\(section.first) \(section.entries.count)\n"
            for entry in section.entries {
                let offset = entry.inUse ? shifted(entry.offset) : entry.offset
                table += String(format: "%010d %05d %@ \n", offset, entry.generation, entry.inUse ? "n" : "f")
            }
        }
        out.append(contentsOf: Array(table.utf8))
        append(xref.trailerStart..<xref.startxrefKeyword)
        out.append(contentsOf: Array("startxref\n\(newStart)\n%%EOF\n".utf8))
        return out
    }

    private typealias Bytes = UnsafeBufferPointer<UInt8>

    /// Object numbers N of every `/ToUnicode N 0 R`, by a plain byte scan (no text copy of the file).
    private static func toUnicodeObjects(in b: Bytes) -> Set<Int> {
        let key = Array("/ToUnicode".utf8)
        var found: Set<Int> = []
        var i = 0
        let end = b.count - key.count
        while i <= end {
            guard b[i] == key[0], b[i..<(i + key.count)].elementsEqual(key) else { i += 1; continue }
            var j = i + key.count
            i = j
            // " N G R" with any PDF whitespace: PDFKit wraps long dictionaries, so "/ToUnicode\n12 0 R" occurs (it did
            // for bold subsets such as PingFangSC-Semibold, whose longer name pushes the key to the line end).
            func skipSpace() -> Bool {
                let start = j
                while j < b.count, [0x20, 0x0A, 0x0D, 0x09, 0x0C, 0x00].contains(b[j]) { j += 1 }
                return j > start
            }
            func integer() -> Int? {
                var value = 0, digits = 0
                while j < b.count, (0x30...0x39).contains(b[j]), digits < 10 { value = value * 10 + Int(b[j] - 0x30); j += 1; digits += 1 }
                return digits > 0 ? value : nil
            }
            guard skipSpace(), let number = integer(), skipSpace(), integer() != nil, skipSpace(),
                  j < b.count, b[j] == 0x52 else { continue }
            found.insert(number)
        }
        return found
    }

    // MARK: - CMap

    /// Maps radical destinations in a ToUnicode CMap; nil if nothing changed. bfchar entries, single- and multi-code
    /// bfrange entries (a range that touches a radical is split into single codes) and array bfranges are all covered.
    static func repairedCMap(_ text: String) -> String? {
        var changed = false
        var out: [String] = []
        var block: (header: String, kind: String, lines: [String], entries: [String], changed: Bool)?
        for line in text.components(separatedBy: "\n") {
            let trimmed = line.trimmingCharacters(in: .whitespaces)
            if block == nil, trimmed.hasSuffix("beginbfchar") || trimmed.hasSuffix("beginbfrange") {
                block = (line, trimmed.hasSuffix("beginbfchar") ? "bfchar" : "bfrange", [], [], false)
                continue
            }
            guard var current = block else { out.append(line); continue }
            if trimmed == "end" + current.kind {
                if current.changed {
                    // Rewritten entries, at most 100 per block (PDF limit), with fresh counts.
                    var i = 0
                    while i < current.entries.count {
                        let chunk = current.entries[i..<min(i + 100, current.entries.count)]
                        out.append("\(chunk.count) begin\(current.kind)")
                        out.append(contentsOf: chunk)
                        out.append("end\(current.kind)")
                        i += 100
                    }
                } else {
                    out.append(current.header)
                    out.append(contentsOf: current.lines)
                    out.append(line)
                }
                block = nil
                continue
            }
            current.lines.append(line)
            if trimmed.isEmpty { block = current; continue }
            if let fixed = current.kind == "bfchar" ? repairedChar(line) : repairedRange(line) {
                current.entries.append(contentsOf: fixed)
                current.changed = true
                changed = true
            } else {
                current.entries.append(line)
            }
            block = current
        }
        if let open = block {  // unterminated block: leave as written
            out.append(open.header)
            out.append(contentsOf: open.lines)
        }
        return changed ? out.joined(separator: "\n") : nil
    }

    /// `<src> <dst>` with a radical in dst → the fixed entry; nil if unchanged or not a plain bfchar line.
    private static func repairedChar(_ line: String) -> [String]? {
        guard !line.contains("[") else { return nil }
        let tokens = hexTokens(in: line)
        guard tokens.count == 2, let dst = repairedDestination(tokens[1]) else { return nil }
        return ["\(tokens[0]) \(dst)"]
    }

    /// `<lo> <hi> <dst>` or `<lo> <hi> [<d0> <d1> …]`; nil if no destination in it is a radical.
    private static func repairedRange(_ line: String) -> [String]? {
        let tokens = hexTokens(in: line)
        guard tokens.count >= 3 else { return nil }
        if line.contains("[") {
            var changed = false
            let dsts = tokens.dropFirst(2).map { token -> String in
                guard let fixed = repairedDestination(token) else { return token }
                changed = true
                return fixed
            }
            return changed ? ["\(tokens[0]) \(tokens[1]) [\(dsts.joined(separator: " "))]"] : nil
        }
        guard tokens.count == 3, let lo = UInt32(hexBody(tokens[0]), radix: 16), let hi = UInt32(hexBody(tokens[1]), radix: 16),
              hi >= lo, hi - lo < 256, var units = utf16Units(tokens[2]), let last = units.last,
              UInt32(last) + (hi - lo) <= 0xFFFF else { return nil }
        if lo == hi {
            guard let dst = repairedDestination(tokens[2]) else { return nil }
            return ["\(tokens[0]) \(tokens[1]) \(dst)"]
        }
        // Consecutive codes map to consecutive destinations: split the range only if one of them is a radical.
        let width = hexBody(tokens[0]).count
        guard (0...(hi - lo)).contains(where: { ideograph(for: UInt32(last) + $0) != nil }) else { return nil }
        var entries: [String] = []
        for k in 0...(hi - lo) {
            units[units.count - 1] = UInt16(UInt32(last) + k)
            let mapped = units.map { ideograph(for: UInt32($0)).map(UInt16.init) ?? $0 }
            let code = "<" + String(format: "%0\(width)x", lo + k) + ">"
            entries.append("\(code) \(code) \(hexString(mapped))")
        }
        return entries
    }

    private static func hexTokens(in line: String) -> [String] {
        var tokens: [String] = []
        var current: String?
        for ch in line {
            if ch == "<" { current = "<" } else if ch == ">", let c = current { tokens.append(c + ">"); current = nil }
            else if current != nil { current?.append(ch) }
        }
        return tokens
    }

    private static func hexBody(_ token: String) -> String {
        String(token.dropFirst().dropLast()).filter { !$0.isWhitespace }
    }

    /// `<2f004e8c>` → [0x2F00, 0x4E8C]; nil if not whole UTF-16BE units.
    private static func utf16Units(_ token: String) -> [UInt16]? {
        let body = Array(hexBody(token))
        guard !body.isEmpty, body.count % 4 == 0 else { return nil }
        var units: [UInt16] = []
        for i in stride(from: 0, to: body.count, by: 4) {
            guard let unit = UInt16(String(body[i..<(i + 4)]), radix: 16) else { return nil }
            units.append(unit)
        }
        return units
    }

    private static func hexString(_ units: [UInt16]) -> String {
        "<" + units.map { String(format: "%04x", $0) }.joined() + ">"
    }

    /// A destination string with every radical unit replaced; nil if it has none.
    private static func repairedDestination(_ token: String) -> String? {
        guard let units = utf16Units(token) else { return nil }
        let mapped = units.map { ideograph(for: UInt32($0)).map(UInt16.init) ?? $0 }
        return mapped == units ? nil : hexString(mapped)
    }

    /// `<2f06>` → `<4e8c>`; nil if the token isn't a single radical with a unified ideograph.
    static func ideograph(forHex token: String) -> String? {
        guard token.count == 6, let units = utf16Units(token), units.count == 1,
              let mapped = ideograph(for: UInt32(units[0])) else { return nil }
        return String(format: "<%04x>", mapped)
    }

    /// The unified ideograph a radical stands for (BMP only), or nil. Kangxi Radicals (U+2F00–U+2FD5) use their
    /// Unicode compatibility decomposition; the CJK Radicals Supplement (U+2E80–U+2EF3) has none (except ⺟ and ⻳),
    /// so it uses `supplement`, Unicode's EquivalentUnifiedIdeograph data limited to standalone forms.
    static func ideograph(for value: UInt32) -> UInt32? {
        switch value {
        case 0x2F00...0x2FDF:
            guard let scalar = Unicode.Scalar(value) else { return nil }
            let mapped = String(Character(scalar)).precomposedStringWithCompatibilityMapping.unicodeScalars
            guard mapped.count == 1, let first = mapped.first, first.value != value, first.value <= 0xFFFF else { return nil }
            return first.value
        case 0x2E80...0x2EFF:
            return supplement[value]
        default:
            return nil
        }
    }

    /// CJK Radicals Supplement → unified ideograph: Unicode's EquivalentUnifiedIdeograph.txt (BMP targets only;
    /// generated 2026-12-10 from https://www.unicode.org/Public/UCD/latest/ucd/EquivalentUnifiedIdeograph.txt).
    static let supplement: [UInt32: UInt32] = [
        0x2E81: 0x5382, 0x2E82: 0x4E5B, 0x2E83: 0x4E5A, 0x2E84: 0x4E59, 0x2E85: 0x4EBB, 0x2E86: 0x5182,  // 厂乛乚乙亻冂
        0x2E88: 0x5200, 0x2E89: 0x5202, 0x2E8A: 0x535C, 0x2E8B: 0x353E, 0x2E8E: 0x5140, 0x2E8F: 0x5C23,  // 刀刂卜㔾兀尣
        0x2E90: 0x5C22, 0x2E92: 0x5DF3, 0x2E93: 0x5E7A, 0x2E94: 0x5F51, 0x2E96: 0x5FC4, 0x2E97: 0x5FC3,  // 尢巳幺彑忄心
        0x2E98: 0x624C, 0x2E99: 0x6535, 0x2E9B: 0x65E1, 0x2E9C: 0x65E5, 0x2E9D: 0x6708, 0x2E9E: 0x6B7A,  // 扌攵旡日月歺
        0x2E9F: 0x6BCD, 0x2EA0: 0x6C11, 0x2EA1: 0x6C35, 0x2EA2: 0x6C3A, 0x2EA3: 0x706C, 0x2EA6: 0x4E2C,  // 母民氵氺灬丬
        0x2EA7: 0x725B, 0x2EA8: 0x72AD, 0x2EA9: 0x738B, 0x2EAB: 0x76EE, 0x2EAC: 0x793A, 0x2EAD: 0x793B,  // 牛犭王目示礻
        0x2EAF: 0x7CF9, 0x2EB0: 0x7E9F, 0x2EB1: 0x7F53, 0x2EB2: 0x7F52, 0x2EB3: 0x34C1, 0x2EB4: 0x5197,  // 糹纟罓罒㓁冗
        0x2EB6: 0x7F8A, 0x2EB9: 0x8002, 0x2EBA: 0x8080, 0x2EBB: 0x807F, 0x2EBC: 0x8089, 0x2EC1: 0x864E,  // 羊耂肀聿肉虎
        0x2EC2: 0x8864, 0x2EC3: 0x8980, 0x2EC4: 0x897F, 0x2EC5: 0x89C1, 0x2EC6: 0x89D2, 0x2EC8: 0x8BA0,  // 衤覀西见角讠
        0x2EC9: 0x8D1D, 0x2ECB: 0x8F66, 0x2ECF: 0x9091, 0x2ED0: 0x9485, 0x2ED1: 0x9577, 0x2ED2: 0x9578,  // 贝车邑钅長镸
        0x2ED3: 0x957F, 0x2ED4: 0x95E8, 0x2ED6: 0x961D, 0x2ED7: 0x96E8, 0x2ED8: 0x9752, 0x2ED9: 0x97E6,  // 长门阝雨青韦
        0x2EDA: 0x9875, 0x2EDB: 0x98CE, 0x2EDC: 0x98DE, 0x2EDD: 0x98DF, 0x2EDF: 0x98E0, 0x2EE0: 0x9963,  // 页风飞食飠饣
        0x2EE2: 0x9A6C, 0x2EE3: 0x9AA8, 0x2EE4: 0x9B3C, 0x2EE5: 0x9C7C, 0x2EE6: 0x9E1F, 0x2EE7: 0x5364,  // 马骨鬼鱼鸟卤
        0x2EE8: 0x9EA6, 0x2EE9: 0x9EC4, 0x2EEA: 0x9EFE, 0x2EEB: 0x6589, 0x2EEC: 0x9F50, 0x2EED: 0x6B6F,  // 麦黄黾斉齐歯
        0x2EEE: 0x9F7F, 0x2EEF: 0x7ADC, 0x2EF0: 0x9F99, 0x2EF1: 0x9F9C, 0x2EF2: 0x4E80, 0x2EF3: 0x9F9F,  // 齿竜龙龜亀龟
    ]

    // MARK: - PDF objects

    /// The object at `offset` rewritten with a repaired, uncompressed CMap stream; nil if it needs no change.
    /// Takes FlateDecode (bare or as a one-element filter array) or unfiltered streams, with a direct or indirect /Length.
    private static func repairedStream(at offset: Int, in b: Bytes, xref: XRef) -> (range: Range<Int>, replacement: [UInt8])? {
        guard let dictStart = find("<<", in: b, from: offset, limit: 64),
              let streamKeyword = find("stream", in: b, from: dictStart, limit: 512) else { return nil }
        let dict = String(decoding: b[dictStart..<streamKeyword], as: UTF8.self)
        let flate = firstMatch(of: "/Filter\\s*(?:\\[\\s*)?/FlateDecode\\s*\\]?", in: dict, group: 0) != nil
        let filters = dict.components(separatedBy: "/Filter").count - 1
        guard !dict.contains("/DecodeParms"), filters == (flate ? 1 : 0),
              !dict.contains("/ASCII"), !dict.contains("/LZW"), !dict.contains("/RunLength") else { return nil }
        let length: Int
        if let direct = firstMatch(of: "/Length\\s+(\\d+)(?!\\d)(?!\\s+\\d+\\s+R)", in: dict).flatMap({ Int($0) }) {
            length = direct
        } else if let ref = firstMatch(of: "/Length\\s+(\\d+)\\s+\\d+\\s+R", in: dict).flatMap({ Int($0) }),
                  let lengthOffset = xref.offsets[ref], let value = integerObject(at: lengthOffset, in: b) {
            length = value
        } else {
            return nil
        }
        var dataStart = streamKeyword + 6
        if dataStart < b.count, b[dataStart] == 0x0D { dataStart += 1 }
        if dataStart < b.count, b[dataStart] == 0x0A { dataStart += 1 }
        guard length >= 0, dataStart + length <= b.count,
              let end = find("endstream", in: b, from: dataStart + length, limit: 16) else { return nil }
        let raw = Array(b[dataStart..<(dataStart + length)])
        guard let plain = flate ? inflateZlib(raw) : raw,
              let text = String(bytes: plain, encoding: .isoLatin1), text.contains("begincmap"),
              let fixed = repairedCMap(text) else { return nil }
        let body = Array(fixed.utf8)
        let replacement = Array("<< /Length \(body.count) >>\nstream\n".utf8) + body + Array("\nendstream".utf8)
        return (dictStart..<(end + 9), replacement)
    }

    /// `N 0 obj 1234 endobj` → 1234.
    private static func integerObject(at offset: Int, in b: Bytes) -> Int? {
        guard offset < b.count, let objKeyword = find("obj", in: b, from: offset, limit: 32) else { return nil }
        let text = String(decoding: b[(objKeyword + 3)..<min(b.count, objKeyword + 40)], as: UTF8.self)
        return text.split(whereSeparator: \.isWhitespace).first.flatMap { Int($0) }
    }

    /// zlib-wrapped DEFLATE (PDF FlateDecode) of unknown size, capped at 16 MB.
    private static func inflateZlib(_ input: [UInt8]) -> [UInt8]? {
        guard input.count > 2, input[0] & 0x0F == 8 else { return nil }
        let raw = Array(input.dropFirst(2))
        var capacity = max(4096, raw.count * 8)
        while capacity <= 16_000_000 {
            var out = [UInt8](repeating: 0, count: capacity)
            let n = compression_decode_buffer(&out, capacity, raw, raw.count, nil, COMPRESSION_ZLIB)
            if n == 0 { return nil }
            if n < capacity { return Array(out.prefix(n)) }
            capacity *= 4
        }
        return nil
    }

    /// The last classic cross-reference table (single section chain only).
    private struct XRef {
        struct Entry { let offset: Int; let generation: Int; let inUse: Bool }
        struct Section { let first: Int; let entries: [Entry] }
        let start: Int
        let sections: [Section]
        let offsets: [Int: Int]
        let trailerStart: Int
        let startxrefKeyword: Int

        init?(_ b: Bytes) {
            let tail = max(0, b.count - 1024)
            guard let keyword = Self.lastIndex(of: "startxref", in: b, from: tail) else { return nil }
            let after = String(decoding: b[(keyword + 9)..<min(b.count, keyword + 40)], as: UTF8.self)
            guard let value = Int(after.split(whereSeparator: \.isWhitespace).first ?? ""), value > 0, value < keyword,
                  b[value..<min(b.count, value + 4)].elementsEqual("xref".utf8),
                  let trailer = PDFToUnicodeRepair.find("trailer", in: b, from: value, limit: keyword - value) else { return nil }
            let trailerDict = String(decoding: b[trailer..<keyword], as: UTF8.self)
            guard !trailerDict.contains("/Prev"), !trailerDict.contains("/XRefStm") else { return nil }
            let lines = String(decoding: b[(value + 4)..<trailer], as: UTF8.self)
                .split(whereSeparator: { $0 == "\n" || $0 == "\r" }).map { $0.trimmingCharacters(in: .whitespaces) }
                .filter { !$0.isEmpty }
            var sections: [Section] = []
            var offsets: [Int: Int] = [:]
            var i = 0
            while i < lines.count {
                let head = lines[i].split(separator: " ")
                guard head.count == 2, let first = Int(head[0]), let count = Int(head[1]), count >= 0, i + count < lines.count else { return nil }
                var entries: [Entry] = []
                for k in 0..<count {
                    let parts = lines[i + 1 + k].split(separator: " ")
                    guard parts.count == 3, let off = Int(parts[0]), let gen = Int(parts[1]) else { return nil }
                    let entry = Entry(offset: off, generation: gen, inUse: parts[2] == "n")
                    if entry.inUse { offsets[first + k] = off }
                    entries.append(entry)
                }
                sections.append(Section(first: first, entries: entries))
                i += 1 + count
            }
            start = value
            self.sections = sections
            self.offsets = offsets
            trailerStart = trailer
            startxrefKeyword = keyword
        }

        static func lastIndex(of needle: String, in b: Bytes, from: Int) -> Int? {
            let n = Array(needle.utf8)
            var i = b.count - n.count
            while i >= from {
                if b[i] == n[0], b[i..<(i + n.count)].elementsEqual(n) { return i }
                i -= 1
            }
            return nil
        }
    }

    private static func find(_ needle: String, in b: Bytes, from: Int, limit: Int) -> Int? {
        let n = Array(needle.utf8)
        let last = min(b.count - n.count, from + limit)
        guard from <= last else { return nil }
        for i in from...last where b[i] == n[0] && b[i..<(i + n.count)].elementsEqual(n) { return i }
        return nil
    }

    private static func firstMatch(of pattern: String, in text: String, group: Int = 1) -> String? {
        guard let regex = try? NSRegularExpression(pattern: pattern),
              let m = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)),
              let r = Range(m.range(at: group), in: text) else { return nil }
        return String(text[r])
    }
}
