import AppKit
import SwiftUI
import UniformTypeIdentifiers

private struct VisualExportingKey: EnvironmentKey { static let defaultValue = false }

extension EnvironmentValues {
    /// True while a picture is rendered for PNG export (light, fixed size, no scrolling).
    var visualExporting: Bool {
        get { self[VisualExportingKey.self] }
        set { self[VisualExportingKey.self] = newValue }
    }
}

/// Copy / Save as PNG for a picture: the content is rendered again with `ImageRenderer` in Light appearance on white,
/// so the file looks the same wherever it is pasted.
@MainActor
enum VisualExport {
    static func png(for model: VisualModel) -> Data? {
        let size = exportSize(for: model)
        guard size.width > 0 else { return nil }
        var figure: some View { VisualFigure(model: model, large: true) }
        let content = Group {
            if case .chart = model { figure.frame(width: size.width) } else { figure.frame(width: size.width, height: size.height) }
        }
            .padding(16)
            .background(Color.white)
            .environment(\.colorScheme, .light)
            .environment(\.visualExporting, true)
        let renderer = ImageRenderer(content: content)
        renderer.scale = 2
        guard let tiff = renderer.nsImage?.tiffRepresentation, let rep = NSBitmapImageRep(data: tiff) else { return nil }
        return rep.representation(using: .png, properties: [:])
    }

    /// Small drawings are scaled up (to about 560 pt wide) so they stay sharp; never wider than 1200 pt.
    static func exportSize(for model: VisualModel) -> CGSize {
        let n = model.naturalSize
        guard n.width > 0, n.height > 0 else { return .zero }
        if case .chart = model { return n }
        var cap: CGFloat = 3 // the same limit the picture itself uses when enlarged
        if case .diagram = model { cap = 2 }
        let scale = min(max(560 / n.width, 1), 1200 / n.width, cap)
        return CGSize(width: n.width * scale, height: n.height * scale)
    }

    static func copy(_ model: VisualModel) -> Bool {
        guard let data = png(for: model) else { return false }
        let pb = NSPasteboard.general
        pb.clearContents()
        return pb.setData(data, forType: .png)
    }

    /// False when the picture could not be rendered or written; a cancelled panel counts as success.
    @discardableResult
    static func save(_ model: VisualModel, suggestedName: String) -> Bool {
        guard let data = png(for: model) else { return false }
        let panel = NSSavePanel()
        panel.allowedContentTypes = [.png]
        panel.nameFieldStringValue = suggestedName.replacingOccurrences(of: "/", with: "-").replacingOccurrences(of: ":", with: "-") + ".png"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return true }
        do { try data.write(to: url, options: .atomic); return true } catch { return false }
    }
}
