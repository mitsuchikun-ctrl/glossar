// Renders Resources/Icon/*.svg to 1024 px PNGs with WebKit (no extra tools needed).
// Usage: swift scripts/render_icon.swift <in.svg> <out.png>
import AppKit
import WebKit

let args = CommandLine.arguments
guard args.count == 3 else { print("usage: render_icon.swift in.svg out.png"); exit(2) }
let svg = try String(contentsOfFile: args[1], encoding: .utf8)
let html = "<html><body style='margin:0;background:transparent'>\(svg)</body></html>"

final class Loader: NSObject, WKNavigationDelegate {
    let out: String
    init(out: String) { self.out = out }
    func webView(_ webView: WKWebView, didFinish navigation: WKNavigation!) {
        DispatchQueue.main.asyncAfter(deadline: .now() + 0.5) {
            let config = WKSnapshotConfiguration()
            config.rect = CGRect(x: 0, y: 0, width: 1024, height: 1024)
            config.snapshotWidth = 1024
            webView.takeSnapshot(with: config) { image, error in
                guard let image, let tiff = image.tiffRepresentation,
                      let rep = NSBitmapImageRep(data: tiff),
                      let png = rep.representation(using: .png, properties: [:]) else {
                    print("snapshot failed: \(String(describing: error))"); exit(1)
                }
                try! png.write(to: URL(fileURLWithPath: self.out))
                exit(0)
            }
        }
    }
}

let app = NSApplication.shared
let web = WKWebView(frame: CGRect(x: 0, y: 0, width: 1024, height: 1024))
web.setValue(false, forKey: "drawsBackground")
let loader = Loader(out: args[2])
web.navigationDelegate = loader
web.loadHTMLString(html, baseURL: nil)
app.run()
