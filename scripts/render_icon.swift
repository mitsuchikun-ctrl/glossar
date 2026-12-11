// Renders one icon SVG to a 1024×1024 PNG with WebKit (no extra tools needed).
// Usage: swift scripts/render_icon.swift <in.svg> <out.png>   (scripts/make_icns.sh runs it for both arts)
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 3 else { FileHandle.standardError.write(Data("usage: render_icon.swift in.svg out.png\n".utf8)); exit(2) }
guard let svg = try? String(contentsOfFile: args[1], encoding: .utf8) else {
    FileHandle.standardError.write(Data("can't read \(args[1])\n".utf8)); exit(1)
}
let html = "<html><body style='margin:0;background:transparent'>\(svg)</body></html>"
let side = 1024

func fail(_ message: String) -> Never {
    FileHandle.standardError.write(Data("render_icon: \(message)\n".utf8))
    exit(1)
}

final class Loader: NSObject, WKNavigationDelegate {
    let out: String
    init(out: String) { self.out = out }

    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: side, height: side)
            config.snapshotWidth = NSNumber(value: side)
            webView.takeSnapshot(with: config) { image, error in
                guard let image else { fail("snapshot failed: \(String(describing: error))") }
                // Retina snapshots come back at 2×: redraw into exactly 1024×1024 pixels.
                guard let rep = NSBitmapImageRep(bitmapDataPlanes: nil, pixelsWide: side, pixelsHigh: side,
                                                 bitsPerSample: 8, samplesPerPixel: 4, hasAlpha: true, isPlanar: false,
                                                 colorSpaceName: .deviceRGB, bytesPerRow: 0, bitsPerPixel: 0) else { fail("no bitmap") }
                rep.size = NSSize(width: side, height: side)
                NSGraphicsContext.saveGraphicsState()
                NSGraphicsContext.current = NSGraphicsContext(bitmapImageRep: rep)
                NSGraphicsContext.current?.imageInterpolation = .high
                image.draw(in: NSRect(x: 0, y: 0, width: side, height: side))
                NSGraphicsContext.restoreGraphicsState()
                guard let png = rep.representation(using: .png, properties: [:]) else { fail("PNG encode failed") }
                do { try png.write(to: URL(fileURLWithPath: self.out)) } catch { fail("can't write \(self.out): \(error)") }
                exit(0)
            }
        }
    }

    func webView(_ webView: WKWebView, didFail navigation: WKNavigation!, withError error: Error) { fail("load failed: \(error)") }
    func webView(_ webView: WKWebView, didFailProvisionalNavigation navigation: WKNavigation!, withError error: Error) {
        fail("load failed: \(error)")
    }
}

let app = NSApplication.shared
app.setActivationPolicy(.prohibited) // no Dock icon while rendering
let web = WKWebView(frame: CGRect(x: 0, y: 0, width: side, height: side))
web.setValue(false, forKey: "drawsBackground")
let loader = Loader(out: args[2])
web.navigationDelegate = loader
web.loadHTMLString(html, baseURL: nil)
DispatchQueue.main.asyncAfter(deadline: .now() + 30) { fail("timed out after 30 s") }
app.run()
