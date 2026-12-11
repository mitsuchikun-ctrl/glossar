import Foundation
import UniformTypeIdentifiers

// SHARED, FROZEN (Stage 5 Step 0). Word: Worker A (WordConverter.swift). EPUB: Worker B (EPUBConverter.swift).

/// What kind of file was opened. Word and EPUB become PDF pages in memory on open (IDEAS §7, approach A), so every
/// feature (quotes, highlights, Box and ask, bilingual, thumbnails, search) works unchanged.
nonisolated enum SourceFormat: Sendable, Equatable {
    case pdf, word, epub

    static let wordType = UTType("org.openxmlformats.wordprocessingml.document") ?? .data

    init?(type: UTType) {
        if type.conforms(to: .pdf) { self = .pdf }
        else if type.conforms(to: Self.wordType) { self = .word }
        else if type.conforms(to: .epub) { self = .epub }
        else { return nil }
    }
}

/// Why a Word or EPUB file couldn't be turned into pages. One calm line each (U16).
enum ConversionError: Error, Equatable {
    /// The file isn't a readable .docx / .epub.
    case unreadable
    /// The EPUB is copy-protected (e.g. bought in Apple Books).
    case protected
    /// It opened but holds no text or images.
    case empty

    @MainActor var message: String {
        switch self {
        case .unreadable: L10n.tr("This file couldn\u{2019}t be read.")
        case .protected: L10n.tr("This book is copy-protected, so Glossar can\u{2019}t open it.")
        case .empty: L10n.tr("This file has no pages to show.")
        }
    }
}

enum DocumentConverter {
    /// PDF data for any supported file. PDFs pass through untouched. Word/EPUB: laid out into pages in memory
    /// (never written next to the original), with the document's headings / table of contents as the PDF outline.
    /// No network access. `progress(done, total)`: EPUB chapters laid out so far (Word reports nothing; it is fast).
    @MainActor
    static func pdfData(from data: Data, format: SourceFormat,
                        progress: (@MainActor (_ done: Int, _ total: Int) -> Void)? = nil) async throws -> Data {
        switch format {
        case .pdf: return data
        case .word: return try await WordConverter.pdfData(from: data)
        case .epub: return try await EPUBConverter.pdfData(from: data, progress: progress)
        }
    }
}
