import Foundation
import PDFKit
import ReaderCore

// OWNER: Stage 6 Worker 3 (Web pages).

/// A clean article → paginated PDF (IDEAS §7, approach A). The article HTML and its images go into a private temp
/// folder and are laid out by the same offline WebKit page renderer as EPUB chapters (JavaScript off, every
/// non-file request blocked). Headings become the outline; the original address goes into the PDF's Subject and
/// Keywords so the window can offer "Open in browser".
enum WebPageConverter {
    /// Prefix of the Keywords entry that holds the page address.
    nonisolated static let sourceKeywordPrefix = "glossar-source:"

    @MainActor
    static func pdfData(article: Article, images: [(data: Data, type: String)?], source: URL) async throws -> Data {
        let folder = try await writeFolder(article: article, images: images, source: source)
        defer { try? FileManager.default.removeItem(at: folder) }
        let renderer = try await EPUBPageRenderer(folder: folder, page: EPUBPageRenderer.PageSetup.forRegion())
        let pages: Data
        do {
            pages = try await renderer.render(folder.appendingPathComponent("article.html"), number: 0)
        } catch EPUBPageRenderer.RenderError.timedOut {
            throw ConversionError.unreadable
        }
        return try await assemble(pages, article: article, source: source)
    }

    /// The article file plus its images (`img-N.ext`), off the main thread (C7).
    @concurrent
    nonisolated static func writeFolder(article: Article, images: [(data: Data, type: String)?], source: URL) async throws -> URL {
        let fm = FileManager.default
        let folder = fm.temporaryDirectory.appendingPathComponent("Glossar-Web", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        do {
            try fm.createDirectory(at: folder, withIntermediateDirectories: true)
            var names: [String?] = []
            for (i, image) in images.enumerated() {
                guard let image else { names.append(nil); continue }
                let name = "img-\(i).\(fileExtension(image.type))"
                try image.data.write(to: folder.appendingPathComponent(name))
                names.append(name)
            }
            while names.count < article.images.count { names.append(nil) }
            let html = ArticleDocument.html(article, source: source, imageFiles: names)
            try Data(html.utf8).write(to: folder.appendingPathComponent("article.html"))
        } catch {
            try? fm.removeItem(at: folder)
            throw ConversionError.unreadable
        }
        return folder
    }

    private nonisolated static func fileExtension(_ type: String) -> String {
        switch type {
        case "image/jpeg", "image/jpg": "jpg"
        case "image/gif": "gif"
        case "image/webp": "webp"
        case "image/avif": "avif"
        case "image/svg+xml": "svg"
        default: "png"
        }
    }

    /// Outline, metadata, serialization and the CJK text repair, off the main thread.
    @concurrent
    nonisolated static func assemble(_ pages: Data, article: Article, source: URL) async throws -> Data {
        guard let printed = PDFDocument(data: pages), printed.pageCount > 0 else { throw ConversionError.empty }
        // A fresh document with the pages moved in: PDFKit drops an outline added to a document read from data when
        // it serializes it (same approach as EPUBConverter.assemble).
        let document = PDFDocument()
        for i in 0..<printed.pageCount {
            if let page = printed.page(at: i) { document.insert(page, at: document.pageCount) }
        }
        let toc = article.headings.map { EPUBTOCEntry(title: $0, path: "article.html", fragment: $0) }
        EPUBOutline.apply(toc, to: document, chapterStart: ["article.html": 0], chapterOrder: ["article.html"])
        var attributes = document.documentAttributes ?? [:]
        attributes[PDFDocumentAttribute.titleAttribute] = article.title
        if let byline = article.byline { attributes[PDFDocumentAttribute.authorAttribute] = byline }
        attributes[PDFDocumentAttribute.subjectAttribute] = source.absoluteString
        attributes[PDFDocumentAttribute.keywordsAttribute] = [sourceKeywordPrefix + source.absoluteString]
        attributes[PDFDocumentAttribute.creatorAttribute] = "Glossar"
        document.documentAttributes = attributes
        try Task.checkCancellation()
        guard let pdf = document.dataRepresentation() else { throw ConversionError.unreadable }
        withExtendedLifetime(printed) {}
        return PDFToUnicodeRepair.repaired(pdf)
    }

    /// The page address a web-page PDF was made from (nil for any other PDF).
    nonisolated static func sourceURL(of document: PDFDocument) -> URL? {
        let attributes = document.documentAttributes ?? [:]
        let keywords = (attributes[PDFDocumentAttribute.keywordsAttribute] as? [String])
            ?? (attributes[PDFDocumentAttribute.keywordsAttribute] as? String).map { [$0] } ?? []
        // The marker says it's ours; the Subject holds the exact address (Keywords may be re-split by PDF writers).
        guard keywords.contains(where: { $0.contains(sourceKeywordPrefix) }) else { return nil }
        if let subject = attributes[PDFDocumentAttribute.subjectAttribute] as? String, let url = URL(string: subject),
           ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        for k in keywords {
            guard let r = k.range(of: sourceKeywordPrefix) else { continue }
            let rest = k[r.upperBound...].prefix { !$0.isWhitespace }
            if let url = URL(string: String(rest)), ["http", "https"].contains(url.scheme?.lowercased() ?? "") { return url }
        }
        return nil
    }
}
