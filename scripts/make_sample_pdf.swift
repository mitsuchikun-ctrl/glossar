// Generates Resources/Sample.pdf (title, headings, English + Chinese paragraphs about how sleep helps memory,
// a small table and list, with a PDF outline). Run: swift scripts/make_sample_pdf.swift Resources/Sample.pdf
import AppKit
import PDFKit

let out = URL(fileURLWithPath: CommandLine.arguments.count > 1 ? CommandLine.arguments[1] : "Sample.pdf")

let en = "PingFang SC"
func font(_ size: CGFloat, bold: Bool = false) -> NSFont {
    NSFont(name: bold ? "\(en)-Semibold" : "\(en)-Regular", size: size)
        ?? NSFont.systemFont(ofSize: size, weight: bold ? .semibold : .regular)
}
func para(_ s: String, _ f: NSFont, space: CGFloat = 10, line: CGFloat = 4) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.paragraphSpacing = space
    p.lineSpacing = line
    return NSAttributedString(string: s + "\n", attributes: [.font: f, .paragraphStyle: p, .foregroundColor: NSColor.black])
}

let title = "How Sleep Helps Memory"
let h1 = "1. Why sleep matters"
let h2 = "2. Sleep stages and memory"
let h3 = "3. Sleep needs by age"
let h4 = "4. Habits that help"
let h5 = "5. 睡眠与记忆"

func tabbed(_ s: String, _ f: NSFont) -> NSAttributedString {
    let p = NSMutableParagraphStyle()
    p.paragraphSpacing = 6
    p.tabStops = [NSTextTab(textAlignment: .left, location: 250)]
    return NSAttributedString(string: s + "\n", attributes: [.font: f, .paragraphStyle: p, .foregroundColor: NSColor.black])
}

// Page 1: title, note, sections 1-2.
let page1 = NSMutableAttributedString()
page1.append(para(title, font(26, bold: true), space: 6))
page1.append(para("Sample text for the Glossar demo.", font(11), space: 22))
page1.append(para(h1, font(17, bold: true), space: 8))
page1.append(para("Sleep is not just rest. While we sleep, the brain keeps working: it sorts the day's experiences, strengthens some memories and lets others fade. Most adults need about seven to nine hours of sleep each night.", font(12.5), space: 20, line: 5))
page1.append(para(h2, font(17, bold: true), space: 8))
page1.append(para("Sleep moves through light sleep, deep sleep and REM sleep in cycles of roughly 90 minutes. Deep sleep is linked to the storage of facts and events, while REM sleep is linked to emotional memory and to new connections between ideas. Reviewing the material and then sleeping usually works better than staying up all night to study.", font(12.5), space: 20, line: 5))

// Page 2: age table, habits list, Chinese section.
let page2 = NSMutableAttributedString()
page2.append(para(h3, font(17, bold: true), space: 8))
page2.append(para("General guidance from sleep medicine groups; individual needs vary.", font(11), space: 10))
page2.append(tabbed("Age group\tRecommended sleep", font(12.5, bold: true)))
page2.append(tabbed("Children (6–12 years)\t9–12 hours", font(12.5)))
page2.append(tabbed("Teenagers (13–18 years)\t8–10 hours", font(12.5)))
page2.append(tabbed("Adults (18 years and older)\t7–9 hours", font(12.5)))
page2.append(para("", font(8), space: 12))
page2.append(para(h4, font(17, bold: true), space: 8))
page2.append(para("•  Keep a regular bedtime and wake-up time.", font(12.5), space: 4, line: 5))
page2.append(para("•  Avoid bright screens and heavy meals late in the evening.", font(12.5), space: 4, line: 5))
page2.append(para("•  Keep the bedroom dark, cool and quiet.", font(12.5), space: 20, line: 5))
page2.append(para(h5, font(17, bold: true), space: 8))
page2.append(para("睡眠不只是休息。深度睡眠有助于巩固事实和事件的记忆，快速眼动睡眠则与情绪记忆和创造性联想有关。多数成年人每晚需要七到九小时的睡眠，规律的作息比偶尔补觉更有帮助。", font(12.5), space: 20, line: 6))

let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
let data = NSMutableData()
var box = pageRect
guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else { fatalError("no context") }
// Heading positions are read from the laid-out lines, then written as the PDF outline (PDFKit's own
// outline writer produces no outline on recent macOS, so the outline goes through the PDF context).
let headings = [h1, h2, h3, h4, h5]
var outlineItems: [[String: Any]] = []
for (pageNumber, text) in [page1, page2].enumerated() {
    let setter = CTFramesetterCreateWithAttributedString(text)
    ctx.beginPDFPage(nil)
    let path = CGPath(rect: pageRect.insetBy(dx: 72, dy: 72), transform: nil)
    let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
    CTFrameDraw(frame, ctx)
    let lines = CTFrameGetLines(frame) as! [CTLine]
    var origins = [CGPoint](repeating: .zero, count: lines.count)
    CTFrameGetLineOrigins(frame, CFRange(location: 0, length: 0), &origins)
    for (line, origin) in zip(lines, origins) {
        let r = CTLineGetStringRange(line)
        let lineText = (text.string as NSString).substring(with: NSRange(location: r.location, length: r.length))
            .trimmingCharacters(in: .whitespacesAndNewlines)
        if headings.contains(lineText) {
            let top = origin.y + 72 + 18
            outlineItems.append([
                "Title": lineText,
                "Destination": pageNumber + 1,
                "DestinationRect": CGPoint(x: 0, y: top).dictionaryRepresentation,
            ])
        }
    }
    ctx.endPDFPage()
}
CGPDFContextSetOutline(ctx, ["Children": outlineItems] as CFDictionary)
ctx.closePDF()
try data.write(to: out)
print("wrote \(out.path)")
