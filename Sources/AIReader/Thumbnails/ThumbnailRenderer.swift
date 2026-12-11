import AppKit
import PDFKit

// OWNER: Stage 4 Worker 4 (thumbnails).

/// Page thumbnails for one document. Rendering runs on a private actor with its own copy of the file
/// (PDFKit objects aren't safe to share across threads), so the main thread never draws a page (C7).
/// Images are kept in a size-limited cache; only the pages the sidebar asks for are rendered (C8).
final class ThumbnailRenderer {
    /// Largest thumbnail, in points. The sidebar lays pages out inside this box.
    static let maxSize = CGSize(width: 104, height: 136)

    private let worker: Worker
    private let cache: NSCache<NSNumber, NSImage> = {
        let cache = NSCache<NSNumber, NSImage>()
        cache.totalCostLimit = 48 << 20 // ~48 MB of pixels; 300+ page files stay cheap
        return cache
    }()

    init(data: Data) { worker = Worker(data: data) }

    func unlock(_ password: String) async { await worker.unlock(password) }

    /// The thumbnail if it's already rendered (no flash when scrolling back).
    func cached(_ page: Int) -> NSImage? { cache.object(forKey: page as NSNumber) }

    /// Renders (off the main thread) or returns the cached thumbnail. Nil if the task was cancelled.
    func image(_ page: Int, aspect: CGFloat, scale: CGFloat) async -> NSImage? {
        if let hit = cached(page) { return hit }
        let points = Self.fit(aspect: aspect)
        let pixels = CGSize(width: (points.width * scale).rounded(), height: (points.height * scale).rounded())
        guard let cg = await worker.render(page: page, pixels: pixels), !Task.isCancelled else { return nil }
        let image = NSImage(cgImage: cg, size: points)
        cache.setObject(image, forKey: page as NSNumber, cost: cg.bytesPerRow * cg.height)
        return image
    }

    /// The thumbnail size (points) for a page with this width/height ratio.
    static func fit(aspect: CGFloat) -> CGSize {
        let a = aspect.isFinite && aspect > 0 ? aspect : 0.77
        let box = maxSize
        return a >= box.width / box.height
            ? CGSize(width: box.width, height: (box.width / a).rounded())
            : CGSize(width: (box.height * a).rounded(), height: box.height)
    }

    /// Width/height of a page as shown (crop box, rotation applied).
    static func aspect(of page: PDFPage) -> CGFloat {
        let b = page.bounds(for: .cropBox)
        guard b.width > 0, b.height > 0 else { return 0.77 }
        return page.rotation % 180 == 0 ? b.width / b.height : b.height / b.width
    }

    private actor Worker {
        private let data: Data
        private var password: String?
        private var document: PDFDocument?

        init(data: Data) { self.data = data }

        func unlock(_ password: String) {
            self.password = password
            if let document, document.isLocked { document.unlock(withPassword: password) }
        }

        func render(page index: Int, pixels: CGSize) -> CGImage? {
            // Scrolled past before its turn came: skip the work.
            guard !Task.isCancelled else { return nil }
            if document == nil {
                document = PDFDocument(data: data)
                if let password, let document, document.isLocked { document.unlock(withPassword: password) }
            }
            guard let document, !document.isLocked, let page = document.page(at: index) else { return nil }
            let image = page.thumbnail(of: pixels, for: .cropBox)
            var rect = CGRect(origin: .zero, size: pixels)
            return image.cgImage(forProposedRect: &rect, context: nil, hints: nil)
        }
    }
}
