import CoreGraphics
import Foundation

// SHARED, FROZEN (Stage 3 Step 0). Contract: specs/stage3-interfaces.md §1. Change only via the Code Lead.

/// One picture sent to the model with a request (Box and ask: the page with the user's box drawn on it).
public struct ImageAttachment: Sendable, Equatable, Hashable {
    /// Longest side, in pixels, an attachment should have (Claude's recommended maximum; fine for GPT/Gemini/Qwen VL).
    public static let maxLongSide = 1_568

    /// PNG bytes.
    public var png: Data
    /// One English line telling the model what the picture is, e.g.
    /// "Page 4 of the document. The user's box is drawn as a red rectangle." Providers send it as a text part
    /// right before the image (and text-only fallbacks may send it alone).
    public var description: String
    public var pixelWidth: Int
    public var pixelHeight: Int

    public init(png: Data, description: String, pixelWidth: Int, pixelHeight: Int) {
        self.png = png
        self.description = description
        self.pixelWidth = pixelWidth
        self.pixelHeight = pixelHeight
    }

    public var mediaType: String { "image/png" }
    /// `data:image/png;base64,…` (OpenAI-compatible `image_url`).
    public var dataURL: String { "data:image/png;base64," + png.base64EncodedString() }
}
