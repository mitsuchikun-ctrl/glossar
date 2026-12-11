import Foundation
import PDFKit
import ReaderCore

// OWNER: Stage 5 Worker B.

enum EPUBConverter {
    /// An .epub's chapters laid out as pages in spine order, the book's table of contents as the PDF outline.
    /// Parsing, unpacking, assembling, the outline and serializing run off the main thread; only WebKit layout runs
    /// on main, one chapter at a time, offline. `progress(done, total)` is called on the main actor before each
    /// chapter is laid out (`done` chapters finished of `total`) and once more with `total, total` before the pages
    /// are assembled, so a long book can show "Opening… 12 of 140".
    @MainActor
    static func pdfData(from data: Data, progress: (@MainActor (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> Data {
        let book = try await unpack(data)
        defer { try? FileManager.default.removeItem(at: book.folder) }

        let renderer = try await EPUBPageRenderer(folder: book.folder, page: EPUBPageRenderer.PageSetup.forRegion())
        var chapters: [Chapter] = []
        let total = book.spine.count
        for (index, path) in book.spine.enumerated() {
            try Task.checkCancellation()  // the window closed while a long book was still being laid out
            progress?(index, total)
            do {
                let file = book.folder.appendingPathComponent(book.renderPaths[path] ?? path)
                chapters.append(Chapter(path: path, pdf: try await renderer.render(file, number: index)))
            } catch is CancellationError {
                throw CancellationError()
            } catch EPUBPageRenderer.RenderError.timedOut {
                throw ConversionError.unreadable  // a chapter WebKit can't finish in 30 s
            } catch {
                continue  // one bad chapter doesn't sink the book
            }
        }
        progress?(total, total)
        return try await assemble(chapters, toc: book.toc, title: book.title)
    }

    /// One laid-out chapter: its archive path and its pages as PDF data.
    struct Chapter: Sendable {
        let path: String
        let pdf: Data
    }

    /// Chapter PDFs → one document with the outline, serialized and text-repaired. Off the main thread (C7): the
    /// outline's anchor lookups read page text and `dataRepresentation()` of a whole book takes seconds.
    @concurrent
    nonisolated static func assemble(_ chapters: [Chapter], toc: [EPUBTOCEntry], title: String?) async throws -> Data {
        // Every PDFKit object (the chapter documents and the merged one) is freed before the text repair makes its
        // copy, so a huge book holds the serialized PDF only once or twice, not the page trees as well.
        let pdf = try autoreleasepool { try merged(chapters, toc: toc, title: title) }
        // Chinese characters written as Kangxi radicals by Core Graphics → real ideographs.
        return PDFToUnicodeRepair.repaired(pdf)
    }

    private nonisolated static func merged(_ chapters: [Chapter], toc: [EPUBTOCEntry], title: String?) throws -> Data {
        let output = PDFDocument()
        var keepAlive: [PDFDocument] = []  // chapter PDFs own the pages moved into `output`
        var chapterStart: [String: Int] = [:]
        var chapterOrder: [String] = []
        for chapter in chapters {
            try Task.checkCancellation()
            guard let document = PDFDocument(data: chapter.pdf), document.pageCount > 0 else { continue }
            if chapterStart[chapter.path] == nil { chapterStart[chapter.path] = output.pageCount; chapterOrder.append(chapter.path) }
            for i in 0..<document.pageCount {
                if let page = document.page(at: i) { output.insert(page, at: output.pageCount) }
            }
            keepAlive.append(document)
        }
        guard output.pageCount > 0 else { throw ConversionError.empty }

        EPUBOutline.apply(toc, to: output, chapterStart: chapterStart, chapterOrder: chapterOrder)
        if let title { output.documentAttributes?[PDFDocumentAttribute.titleAttribute] = title }
        try Task.checkCancellation()
        guard let pdf = output.dataRepresentation() else { throw ConversionError.unreadable }
        withExtendedLifetime(keepAlive) {}
        return pdf
    }

    /// What `unpack` hands to the main actor: a private temp folder holding the book's files (chapters already
    /// carrying the reading stylesheet), plus reading order and contents.
    struct UnpackedBook: Sendable {
        let folder: URL
        let title: String?
        let spine: [String]
        let toc: [EPUBTOCEntry]
        /// Spine chapters that aren't well-formed XML → the `.html` copy to lay out instead (WebKit stops an XHTML
        /// file at its first XML error; its HTML parser is tolerant).
        let renderPaths: [String: String]
    }

    /// Parses the package and writes its files to a fresh temp folder. Off the main thread (C7).
    @concurrent
    nonisolated static func unpack(_ data: Data) async throws -> UnpackedBook {
        let archive: ZIPArchive
        let package: EPUBPackage
        do {
            (archive, package) = try EPUBPackage.parse(data: data)
        } catch EPUBError.protected {
            throw ConversionError.protected
        } catch EPUBError.empty {
            throw ConversionError.empty
        } catch {
            throw ConversionError.unreadable
        }

        let fm = FileManager.default
        var renderPaths: [String: String] = [:]
        let folder = fm.temporaryDirectory.appendingPathComponent("AIReader-EPUB", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            let spine = Set(package.spine)
            let names = Set(archive.entries.map(\.path))
            for entry in archive.entries where !entry.path.hasPrefix("META-INF/") {
                var bytes = try archive.data(for: entry)
                let lower = entry.path.lowercased()
                let isHTML = lower.hasSuffix(".html") || lower.hasSuffix(".htm")
                if spine.contains(entry.path) {
                    // Checked before the stylesheet goes in (the check is on the book's own markup).
                    let tolerant = !isHTML && !EPUBPackage.isWellFormedXML(bytes)
                    bytes = EPUBStyle.inject(into: bytes)
                    if tolerant {
                        var copy = entry.path + ".html"
                        while names.contains(copy) { copy = entry.path + "-\(UUID().uuidString.prefix(8)).html" }
                        let url = folder.appendingPathComponent(copy)
                        try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                        try bytes.write(to: url)
                        renderPaths[entry.path] = copy
                    }
                } else if isHTML || lower.hasSuffix("xhtml") || lower.hasSuffix(".xml") || lower.hasSuffix(".svg") {
                    bytes = EPUBPackage.removingNetworkHints(data: bytes)  // pages a chapter may frame, any charset
                }
                let url = folder.appendingPathComponent(entry.path)
                try fm.createDirectory(at: url.deletingLastPathComponent(), withIntermediateDirectories: true)
                try bytes.write(to: url)
            }
        } catch {
            try? fm.removeItem(at: folder)
            throw ConversionError.unreadable
        }
        return UnpackedBook(folder: folder, title: package.title, spine: package.spine, toc: package.toc,
                            renderPaths: renderPaths)
    }
}

/// The book's table of contents → nested PDFOutline. Runs off the main thread, inside `assemble`.
nonisolated enum EPUBOutline {
    static func apply(_ toc: [EPUBTOCEntry], to document: PDFDocument, chapterStart: [String: Int], chapterOrder: [String]) {
        guard !toc.isEmpty else { return }
        // Pages of each chapter: from its start to the next chapter's start.
        var chapterEnd: [String: Int] = [:]
        for (i, path) in chapterOrder.enumerated() {
            let next = i + 1 < chapterOrder.count ? chapterStart[chapterOrder[i + 1]] ?? document.pageCount : document.pageCount
            chapterEnd[path] = next
        }
        let root = PDFOutline()
        // Anchors are found by searching page text, which is slow; huge collected works (thousands of anchors) point
        // each entry at its chapter's first page instead.
        var texts = PageTexts(document: document, enabled: anchorCount(toc) <= 400)
        add(toc, to: root, texts: &texts, start: chapterStart, end: chapterEnd)
        if root.numberOfChildren > 0 { document.outlineRoot = root }
    }

    /// Adds entries; returns the first page index used, so a label-only group can point at its first child.
    @discardableResult
    private static func add(_ entries: [EPUBTOCEntry], to parent: PDFOutline, texts: inout PageTexts,
                            start: [String: Int], end: [String: Int]) -> Int? {
        let document = texts.document
        var first: Int?
        for entry in entries {
            let item = PDFOutline()
            item.label = entry.title
            let childFirst = add(entry.children, to: item, texts: &texts, start: start, end: end)
            var index: Int?
            if let path = entry.path, let s = start[path] {
                index = s
                if entry.fragment != nil, let e = end[path] { index = texts.page(containing: entry.title, from: s, to: e) ?? s }
            }
            guard let target = index ?? childFirst, let page = document.page(at: target) else { continue }
            let top = page.bounds(for: .mediaBox).maxY
            item.destination = PDFDestination(page: page, at: NSPoint(x: 0, y: top))
            parent.insertChild(item, at: parent.numberOfChildren)
            if first == nil { first = target }
        }
        return first
    }

    /// Page text without whitespace, read once per page (PDFPage.string is slow on long books).
    private struct PageTexts {
        let document: PDFDocument
        private var cache: [Int: String] = [:]

        let enabled: Bool

        init(document: PDFDocument, enabled: Bool) {
            self.document = document
            self.enabled = enabled
        }

        /// An anchor inside a chapter: the first page of that chapter whose text contains the entry's title.
        mutating func page(containing title: String, from start: Int, to end: Int) -> Int? {
            let needle = EPUBOutline.squeeze(title)
            guard enabled, !needle.isEmpty, start < end else { return nil }
            for i in start..<min(end, start + 200) {
                let text = cache[i] ?? EPUBOutline.squeeze(document.page(at: i)?.string ?? "")
                cache[i] = text
                if text.contains(needle) { return i }
            }
            return nil
        }
    }

    private static func anchorCount(_ entries: [EPUBTOCEntry]) -> Int {
        entries.reduce(0) { $0 + ($1.fragment == nil ? 0 : 1) + anchorCount($1.children) }
    }

    fileprivate static func squeeze(_ s: String) -> String { s.filter { !$0.isWhitespace } }
}
