import AppKit
import UniformTypeIdentifiers

// OWNER: Stage 6 Worker 3 (Web pages). Share → Glossar (IDEAS §7).

/// The Share extension: takes the shared web address (or the first address in shared text), hands it to Glossar as
/// `glossar://web?url=<encoded>` and closes. No window of its own, no network: the app does the download.
@objc(ShareViewController)
final class ShareViewController: NSViewController {
    override var nibName: NSNib.Name? { nil }

    override func loadView() {
        view = NSView(frame: NSRect(x: 0, y: 0, width: 1, height: 1))
    }

    override func viewDidLoad() {
        super.viewDidLoad()
        let items = (extensionContext?.inputItems as? [NSExtensionItem]) ?? []
        let providers = items.flatMap { $0.attachments ?? [] }
        let texts = items.compactMap { $0.attributedContentText?.string }
        Task { @MainActor in
            let url = await Self.firstWebURL(providers: providers, texts: texts)
            self.finish(with: url)
        }
    }

    private func finish(with url: URL?) {
        guard let url, let link = Self.glossarLink(for: url) else {
            extensionContext?.cancelRequest(withError: NSError(domain: NSCocoaErrorDomain, code: NSUserCancelledError))
            return
        }
        NSWorkspace.shared.open(link)
        extensionContext?.completeRequest(returningItems: nil, completionHandler: nil)
    }

    /// `glossar://web?url=…`, the address fully percent-encoded so `&`, `#` and `+` survive.
    static func glossarLink(for url: URL) -> URL? {
        var allowed = CharacterSet.alphanumerics
        allowed.insert(charactersIn: "-._~")
        guard let encoded = url.absoluteString.addingPercentEncoding(withAllowedCharacters: allowed) else { return nil }
        return URL(string: "glossar://web?url=" + encoded)
    }

    private static func firstWebURL(providers: [NSItemProvider], texts: [String]) async -> URL? {
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.url.identifier) {
            if let url = await load(NSURL.self, from: provider).map({ $0 as URL }), isWeb(url) { return url }
        }
        for provider in providers where provider.hasItemConformingToTypeIdentifier(UTType.plainText.identifier) {
            if let text = await loadString(from: provider), let url = firstWebURL(in: text) { return url }
        }
        for text in texts { if let url = firstWebURL(in: text) { return url } }
        return nil
    }

    private static func load<T: NSItemProviderReading & Sendable>(_ type: T.Type, from provider: NSItemProvider) async -> T? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: type) { object, _ in continuation.resume(returning: object as? T) }
        }
    }

    /// Text is bridged to `String` inside the callback: `NSString` isn't `Sendable`.
    private static func loadString(from provider: NSItemProvider) async -> String? {
        await withCheckedContinuation { continuation in
            _ = provider.loadObject(ofClass: NSString.self) { object, _ in
                continuation.resume(returning: (object as? NSString).map { $0 as String })
            }
        }
    }

    private static func isWeb(_ url: URL) -> Bool { ["http", "https"].contains(url.scheme?.lowercased() ?? "") }

    private static func firstWebURL(in text: String) -> URL? {
        guard let detector = try? NSDataDetector(types: NSTextCheckingResult.CheckingType.link.rawValue) else { return nil }
        for match in detector.matches(in: text, range: NSRange(text.startIndex..., in: text)) {
            if let url = match.url, isWeb(url) { return url }
        }
        return nil
    }
}
