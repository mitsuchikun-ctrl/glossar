import AppKit
import ReaderCore
import SwiftUI
import UniformTypeIdentifiers

final class AppDelegate: NSObject, NSApplicationDelegate {
    private var zoomMonitor: Any?

    /// --demo opens the sample directly instead of the Open panel.
    func applicationShouldOpenUntitledFile(_ sender: NSApplication) -> Bool {
        !LaunchOptions.isDemo && LaunchOptions.convertJob == nil
    }

    func applicationDidFinishLaunching(_ notification: Notification) {
        // Services → Open in Glossar (selected link or text in Safari, Chrome…).
        NSApp.servicesProvider = WebServiceProvider.shared
        if let job = LaunchOptions.convertJob {
            Task { @MainActor in
                do {
                    let data = try Data(contentsOf: job.input)
                    let type = UTType(filenameExtension: job.input.pathExtension) ?? .data
                    guard let format = SourceFormat(type: type) else { throw ConversionError.unreadable }
                    try await DocumentConverter.pdfData(from: data, format: format).write(to: job.output)
                    exit(0)
                } catch {
                    FileHandle.standardError.write(Data("convert failed: \(error)\n".utf8))
                    exit(1)
                }
            }
            return
        }
        // ⌘= zooms in too (the menu item owns ⌘+, and a menu item can have only one key equivalent).
        zoomMonitor = NSEvent.addLocalMonitorForEvents(matching: .keyDown) { event in
            let flags = event.modifierFlags.intersection(.deviceIndependentFlagsMask)
            guard flags == .command, event.charactersIgnoringModifiers == "=",
                  let model = TabRegistry.shared.model(for: NSApp.keyWindow) else { return event }
            model.zoomIn()
            return nil
        }
        guard LaunchOptions.isDemo, let url = LaunchOptions.sampleURL else { return }
        NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { first, _, _ in
            guard LaunchOptions.isDemoTabs else { return }
            self.openSecondDemoTab(after: first)
        }
    }

    /// S6 hook (Step 0): `glossar://open?…` note links (Worker 1), `glossar://web?url=…` from the Share extension
    /// (Worker 3).
    func application(_ application: NSApplication, open urls: [URL]) {
        // Implementing this delegate method stops AppKit's own file opening, so files are opened here (Finder
        // double-click, Open With, Dock drops). Saved .html pages go through the web-page path.
        for url in urls where url.isFileURL {
            if WebPageOpener.canOpen(url) {
                WebPageOpener.open(url: url)
            } else {
                NSDocumentController.shared.openDocument(withContentsOf: url, display: true) { _, _, _ in }
            }
        }
        // Web links handed to Glossar (Open With, Services, drops on the Dock icon).
        for url in urls where url.scheme == "http" || url.scheme == "https" { WebPageOpener.open(url: url) }
        for url in urls where url.scheme == "glossar" {
            switch url.host {
            case "open": NoteLinkHandler.open(url)
            case "web":
                // Links can come from any web page or email: only http(s) addresses, never local files.
                if let raw = URLComponents(url: url, resolvingAgainstBaseURL: false)?.queryItems?.first(where: { $0.name == "url" })?.value,
                   let target = WebPageFetcher.normalized(raw), !target.isFileURL { WebPageOpener.open(url: target) }
            default: break
            }
        }
    }

    /// The "+" button of the tab bar.
    @objc func newWindowForTab(_ sender: Any?) {
        NSDocumentController.shared.openDocument(nil)
    }

    /// --demo-tabs: a copy of the sample under another name, opened as a second tab of the same window.
    private func openSecondDemoTab(after first: NSDocument?) {
        guard let source = LaunchOptions.sampleURL else { return }
        let folder = FileManager.default.temporaryDirectory.appendingPathComponent("AIReaderDemoTabs", isDirectory: true)
        let copy = folder.appendingPathComponent("Sample Copy.pdf")
        try? FileManager.default.createDirectory(at: folder, withIntermediateDirectories: true)
        try? FileManager.default.removeItem(at: copy)
        guard (try? FileManager.default.copyItem(at: source, to: copy)) != nil else { return }
        let firstWindow = first?.windowControllers.first?.window
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            NSDocumentController.shared.openDocument(withContentsOf: copy, display: true) { second, _, _ in
                guard let a = firstWindow, let b = second?.windowControllers.first?.window else { return }
                DispatchQueue.main.asyncAfter(deadline: .now() + 0.3) {
                    // If tabbing didn't merge them by itself, do it explicitly.
                    if a.tabGroup !== b.tabGroup || a.tabGroup?.windows.count ?? 0 < 2 {
                        a.addTabbedWindow(b, ordered: .above)
                    }
                    b.makeKeyAndOrderFront(nil)
                }
            }
        }
    }
}

@main
struct AIReaderApp: App {
    @NSApplicationDelegateAdaptor(AppDelegate.self) private var delegate

    var body: some Scene {
        DocumentGroup(viewing: PDFFile.self) { configuration in
            ReaderWindow(file: configuration.document, url: configuration.fileURL)
        }
        .defaultSize(width: 1100, height: 760)
        .commands { ReaderCommands() }

        Settings {
            SettingsView()
                .helperOverlay(HelperModel.shared) // S7 hook: the guide also runs in Settings
        }
        .windowResizability(.contentSize)
    }
}
