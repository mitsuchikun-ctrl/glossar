import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

// OWNER: Stage 6 Worker 2 (Share export). Apple's share picker with Glossar's own items on top (IDEAS §6):
// Save as Markdown…, Save to Obsidian Vault, Copy as Rich Text, Copy as Markdown.

/// What happened, for a quiet confirmation on the button that opened the picker.
enum ShareOutcome {
    case copied
    case saved(URL)
}

@MainActor
final class SharePresenter: NSObject, NSSharingServicePickerDelegate {
    /// The picker's delegate is weak: the open picker's presenter lives here until the next one.
    private static var current: SharePresenter?
    static let vaultKey = "share.obsidianVault"

    private let payload: SharePayload
    private let onDone: ((ShareOutcome) -> Void)?
    private var rendered: [Int: Data]?
    /// Where the picker was opened: the "Saved to …" line appears there.
    private weak var anchorView: NSView?
    private var anchorRect: NSRect?
    private var anchorEdge: NSRectEdge = .minY
    private var notice: NSPopover?

    private init(payload: SharePayload, onDone: ((ShareOutcome) -> Void)?) {
        self.payload = payload
        self.onDone = onDone
    }

    /// Opens the standard share picker below `rect` of `view`.
    static func show(_ payload: SharePayload, from view: NSView, rect: NSRect? = nil, edge: NSRectEdge = .minY,
                     onDone: ((ShareOutcome) -> Void)? = nil) {
        current?.notice?.close()
        let presenter = SharePresenter(payload: payload, onDone: onDone)
        presenter.anchorView = view
        presenter.anchorRect = rect
        presenter.anchorEdge = edge
        current = presenter
        let picker = NSSharingServicePicker(items: presenter.pickerItems())
        picker.delegate = presenter
        picker.show(relativeTo: rect ?? view.bounds, of: view, preferredEdge: edge)
    }

    // MARK: Items

    /// Rich text (other apps read its plain text too) plus each picture as a PNG file, so Mail, Notes and Messages
    /// get the charts as attachments.
    private func pickerItems() -> [Any] {
        var items: [Any] = [ShareRichText.attributed(payload.markdown, images: [:])]
        let images = pngs()
        guard !images.isEmpty else { return items }
        let folder = FileManager.default.temporaryDirectory
            .appendingPathComponent("Glossar Share", isDirectory: true)
            .appendingPathComponent(UUID().uuidString, isDirectory: true)
        guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return items }
        for i in images.keys.sorted() {
            let url = folder.appendingPathComponent(ShareMarkdown.fileBaseName(payload.documentName) + " \(i + 1).png")
            if (try? images[i]!.write(to: url, options: .atomic)) != nil { items.append(url) }
        }
        return items
    }

    /// PNGs of the pictures, rendered once (light, 2×) with the same renderer as Copy Image.
    private func pngs() -> [Int: Data] {
        if let rendered { return rendered }
        var out: [Int: Data] = [:]
        for (i, visual) in ShareMarkdown.visuals(in: payload.markdown).enumerated() {
            let model = VisualModel.make(kind: visual.kind, source: visual.source)
            if case .failed = model { continue }
            if let data = VisualExport.png(for: model) { out[i] = data }
        }
        rendered = out
        return out
    }

    // MARK: NSSharingServicePickerDelegate

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, sharingServicesForItems items: [Any],
                              proposedSharingServices proposedServices: [NSSharingService]) -> [NSSharingService] {
        own() + proposedServices
    }

    func sharingServicePicker(_ sharingServicePicker: NSSharingServicePicker, didChoose service: NSSharingService?) {
        service?.subject = payload.title
    }

    private func own() -> [NSSharingService] {
        func item(_ title: String, _ symbol: String, _ action: @escaping @MainActor () -> Void) -> NSSharingService {
            let image = NSImage(systemSymbolName: symbol, accessibilityDescription: nil) ?? NSImage()
            return NSSharingService(title: title, image: image, alternateImage: nil) { MainActor.assumeIsolated { action() } }
        }
        return [
            item(L10n.tr("Save as Markdown\u{2026}"), "arrow.down.doc") { [self] in saveMarkdown() },
            item(L10n.tr("Save to Obsidian Vault"), "tray.and.arrow.down") { [self] in saveToVault() },
            item(L10n.tr("Copy for Feishu / Word"), "doc.richtext") { [self] in copyRichText() },
            item(L10n.tr("Copy as Markdown"), "text.document") { [self] in copyMarkdown() },
        ]
    }

    // MARK: Glossar's items

    private func copyMarkdown() {
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.setString(payload.markdown, forType: .string)
        onDone?(.copied)
    }

    /// RTFD (pictures inline), RTF, HTML (pictures as data URIs, for Feishu Docs and web editors) and plain text.
    private func copyRichText() {
        let images = pngs()
        let rich = ShareRichText.attributed(payload.markdown, images: images)
        let range = NSRange(location: 0, length: rich.length)
        let item = NSPasteboardItem()
        if let rtfd = rich.rtfd(from: range, documentAttributes: [.documentType: NSAttributedString.DocumentType.rtfd]) {
            item.setData(rtfd, forType: .rtfd)
        }
        let plainRich = ShareRichText.attributed(payload.markdown, images: [:])
        if let rtf = plainRich.rtf(from: NSRange(location: 0, length: plainRich.length),
                                   documentAttributes: [.documentType: NSAttributedString.DocumentType.rtf]) {
            item.setData(rtf, forType: .rtf)
        }
        let uris = images.mapValues { "data:image/png;base64," + $0.base64EncodedString() }
        item.setString(ShareHTML.render(payload.markdown, images: uris), forType: .html)
        item.setString(plainRich.string, forType: .string)
        let pb = NSPasteboard.general
        pb.clearContents()
        pb.writeObjects([item])
        onDone?(.copied)
    }

    private func saveMarkdown() {
        let panel = NSSavePanel()
        panel.allowedContentTypes = [UTType(filenameExtension: "md") ?? .plainText]
        panel.nameFieldStringValue = (payload.fileBase ?? ShareMarkdown.fileBaseName(payload.documentName)) + ".md"
        panel.canCreateDirectories = true
        guard panel.runModal() == .OK, let url = panel.url else { return }
        let base = url.deletingPathExtension().lastPathComponent
        let folder = base + " images"
        let text = withImages(payload.markdown, in: url.deletingLastPathComponent().appendingPathComponent(folder),
                              relativeFolder: folder, fileStem: "picture")
        write(text, to: url)
    }

    /// Appends to `<vault>/Glossar/<document>.md`; pictures go to `<vault>/Glossar/images/`.
    private func saveToVault() {
        guard let vault = vaultFolder() else { return }
        let dir = vault.appendingPathComponent("Glossar", isDirectory: true)
        let base = ShareMarkdown.fileBaseName(payload.documentName)
        let file = dir.appendingPathComponent(base + ".md")
        do { try FileManager.default.createDirectory(at: dir, withIntermediateDirectories: true) } catch { return failed() }
        let stamp = Self.stampFormatter.string(from: Date())
        let part = withImages(payload.part, in: dir.appendingPathComponent("images", isDirectory: true),
                              relativeFolder: "images", fileStem: base + " " + stamp)
        let title = (payload.documentName as NSString).deletingPathExtension
        if payload.replacesVaultFile {
            write(ShareMarkdown.appending(part, to: nil, title: title), to: file)
            return
        }
        // Appending: never replace a note we can't read (e.g. not UTF-8).
        if FileManager.default.fileExists(atPath: file.path) {
            guard let existing = try? String(contentsOf: file, encoding: .utf8) else { return unreadable(file) }
            write(ShareMarkdown.appending(part, to: existing, title: title), to: file)
        } else {
            write(ShareMarkdown.appending(part, to: nil, title: title), to: file)
        }
    }

    /// The vault chosen once (remembered); asks again if that folder is gone.
    private func vaultFolder() -> URL? {
        if let path = UserDefaults.standard.string(forKey: Self.vaultKey) {
            var isDir: ObjCBool = false
            if FileManager.default.fileExists(atPath: path, isDirectory: &isDir), isDir.boolValue {
                return URL(fileURLWithPath: path, isDirectory: true)
            }
        }
        let panel = NSOpenPanel()
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.canCreateDirectories = true
        panel.allowsMultipleSelection = false
        panel.prompt = L10n.tr("Choose Vault")
        panel.message = L10n.tr("Choose your Obsidian vault. Glossar saves into a Glossar folder inside it.")
        guard panel.runModal() == .OK, let url = panel.url else { return nil }
        UserDefaults.standard.set(url.path, forKey: Self.vaultKey)
        return url
    }

    /// Writes the pictures as PNG files into `folder` and points the Markdown at them; a picture that can't be
    /// written keeps its text fence.
    private func withImages(_ markdown: String, in folder: URL, relativeFolder: String, fileStem: String) -> String {
        let images = pngs()
        let visuals = ShareMarkdown.visuals(in: payload.markdown)
        guard !images.isEmpty else { return markdown }
        // `part` and `markdown` hold the same pictures in the same order (part is markdown without its title).
        let offset = max(0, visuals.count - ShareMarkdown.visuals(in: markdown).count)
        var made = false
        return ShareMarkdown.replacingVisuals(in: markdown) { i, kind in
            guard let data = images[i + offset] else { return nil }
            if !made {
                guard (try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)) != nil else { return nil }
                made = true
            }
            let name = "\(fileStem) \(i + 1).png"
            guard (try? data.write(to: folder.appendingPathComponent(name), options: .atomic)) != nil else { return nil }
            return ShareMarkdown.imageLink(alt: Self.altText(kind), relativePath: relativeFolder + "/" + name)
        }
    }

    private static func altText(_ kind: VisualKind) -> String {
        switch kind {
        case .chart: L10n.tr("Chart")
        case .mermaid: L10n.tr("Diagram")
        case .svg: L10n.tr("Picture")
        }
    }

    private func write(_ text: String, to url: URL) {
        do {
            try Data(text.utf8).write(to: url, options: .atomic)
            onDone?(.saved(url))
            showSavedNotice(url)
        } catch {
            failed()
        }
    }

    private func failed() {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Couldn\u{2019}t save the file.")
        alert.informativeText = L10n.tr("Check that the folder still exists and you can write to it.")
        alert.runModal()
    }

    /// The vault note exists but isn't UTF-8 text: leave it alone and say so.
    private func unreadable(_ file: URL) {
        let alert = NSAlert()
        alert.messageText = L10n.tr("Couldn\u{2019}t add to \u{201C}%@\u{201D}.", file.lastPathComponent)
        alert.informativeText = L10n.tr("It isn\u{2019}t plain UTF-8 text, so Glossar left it unchanged.")
        alert.runModal()
    }

    /// One quiet line where Share was clicked: "Saved to <file>" and Show in Finder. Closes on a click elsewhere
    /// or after a few seconds.
    private func showSavedNotice(_ url: URL) {
        guard let view = anchorView, view.window != nil else { return }
        let popover = NSPopover()
        popover.behavior = .transient
        popover.animates = !Motion.reduce
        popover.contentViewController = NSHostingController(rootView: SavedNoticeView(url: url) { [weak popover] in
            popover?.close()
        })
        popover.show(relativeTo: anchorRect ?? view.bounds, of: view, preferredEdge: anchorEdge)
        notice = popover
        Task { [weak popover] in
            try? await Task.sleep(for: .seconds(6))
            popover?.close()
        }
    }

    private static let stampFormatter: DateFormatter = {
        let f = DateFormatter()
        f.locale = Locale(identifier: "en_US_POSIX")
        f.dateFormat = "yyyy-MM-dd HHmmss"
        return f
    }()
}

/// "Saved to Sample.md   Show in Finder".
private struct SavedNoticeView: View {
    let url: URL
    let close: () -> Void

    var body: some View {
        HStack(spacing: 12) {
            Text(L10n.tr("Saved to %@", url.lastPathComponent))
                .font(.callout)
                .lineLimit(1)
                .truncationMode(.middle)
                .frame(maxWidth: 260, alignment: .leading)
            Button(L10n.tr("Show in Finder")) {
                NSWorkspace.shared.activateFileViewerSelecting([url])
                close()
            }
            .quietAction()
        }
        .padding(.horizontal, 12)
        .padding(.vertical, 8)
        .fixedSize()
    }
}
