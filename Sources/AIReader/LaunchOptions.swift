import AppKit

/// Command-line flags (C5): `--demo`, `--demo-tabs` (the sample in two tabs of one window), `--demo-quote=<text>`, `--demo-bilingual`, `--demo-box=…`, `--demo-helper`, `--launch-probe=<file>` (used by build.sh launch-time).
enum LaunchOptions {
    private static let args = CommandLine.arguments

    static let probePath: String? = args.first { $0.hasPrefix("--launch-probe=") }.map { String($0.dropFirst("--launch-probe=".count)) }
    static let isDemoTabs: Bool = args.contains("--demo-tabs")
    /// Stage 7: `--demo-helper` opens the sample like `--demo` and starts the "Set up AI" helper (sidebar closed,
    /// finished state ignored and never saved). Plain `--demo` never shows the helper.
    static let demoHelper: Bool = args.contains("--demo-helper")
    static let isDemo: Bool = args.contains("--demo") || isDemoTabs || demoHelper || probePath != nil
    static let demoQuote: String? = args.first { $0.hasPrefix("--demo-quote=") }.map { String($0.dropFirst("--demo-quote=".count)) }
    /// Stage 3 (Worker L reads it): `--demo-bilingual` opens the sample in bilingual mode.
    static let demoBilingual: Bool = args.contains("--demo-bilingual")
    /// Stage 3 (Worker B parses it): `--demo-box=<page>,<x>,<y>,<w>,<h>` (1-based page, PDF points) opens with that box and its bubble.
    static let demoBox: String? = args.first { $0.hasPrefix("--demo-box=") }.map { String($0.dropFirst("--demo-box=".count)) }
    /// Stage 5 test hook: `--convert=<in.docx|in.epub>|<out.pdf>` converts one file, writes the PDF and quits
    /// (exit 0, or 1 with the error on stderr). No window opens.
    static let convertJob: (input: URL, output: URL)? = args.first { $0.hasPrefix("--convert=") }.flatMap { arg in
        let parts = arg.dropFirst("--convert=".count).split(separator: "|", maxSplits: 1).map(String.init)
        guard parts.count == 2 else { return nil }
        return (URL(fileURLWithPath: parts[0]), URL(fileURLWithPath: parts[1]))
    }

    static var sampleURL: URL? {
        if let url = Bundle.main.url(forResource: "Sample", withExtension: "pdf") { return url }
        let dev = URL(fileURLWithPath: FileManager.default.currentDirectoryPath).appendingPathComponent("Resources/Sample.pdf")
        return FileManager.default.fileExists(atPath: dev.path) ? dev : nil
    }
}

/// Writes the time of the first visible document view, for `./build.sh launch-time`.
enum LaunchProbe {
    private static var written = false

    static func recordFirstFrame() {
        guard let path = LaunchOptions.probePath, !written else { return }
        written = true
        DispatchQueue.main.async {
            let ms = Int(Date().timeIntervalSince1970 * 1000)
            try? "\(ms)\n".write(toFile: path, atomically: true, encoding: .utf8)
        }
    }
}
