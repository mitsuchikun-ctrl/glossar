import SwiftUI
import UniformTypeIdentifiers

/// Read-only document: PDF, Word or EPUB (C16: the original is never modified). Word and EPUB are turned into
/// PDF pages when the window opens (`DocumentConverter`).
struct PDFFile: FileDocument {
    static let readableContentTypes: [UTType] = [.pdf, SourceFormat.wordType, .epub]
    static let writableContentTypes: [UTType] = []

    let data: Data
    let format: SourceFormat

    init(configuration: ReadConfiguration) throws {
        guard let data = configuration.file.regularFileContents,
              let format = SourceFormat(type: configuration.contentType) else { throw CocoaError(.fileReadCorruptFile) }
        self.data = data
        self.format = format
    }

    func fileWrapper(configuration: WriteConfiguration) throws -> FileWrapper {
        throw CocoaError(.fileWriteNoPermission)
    }
}
