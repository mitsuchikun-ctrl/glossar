// Generates Resources/Sample.pdf (title, headings, English + Chinese paragraphs about EV batteries,
// with a PDF outline). Run: swift scripts/make_sample_pdf.swift Resources/Sample.pdf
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

let title = "Global EV Battery Market Review 2025"
let h1 = "1. Market size and growth"
let h2 = "2. Chemistry mix: LFP vs NCM"
let h3 = "3. 中国市场装车量"

let body = NSMutableAttributedString()
body.append(para(title, font(26, bold: true), space: 6))
body.append(para("Illustrative figures for the AI Reader demo. Not real market data.", font(11), space: 22))
body.append(para(h1, font(17, bold: true), space: 8))
body.append(para("Global electric-vehicle battery installations reached 1,187 GWh in 2025, up 31% from the year before. China accounted for roughly 62% of the total, followed by Europe at 17% and North America at 11%. Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs.", font(12.5), space: 20, line: 5))
body.append(para(h2, font(17, bold: true), space: 8))
body.append(para("Lithium iron phosphate (LFP) cells cost about 20% less per kilowatt-hour than nickel-cobalt-manganese (NCM) cells, but store less energy per kilogram. As a result, automakers keep NCM for long-range models and move mass-market cars to LFP. Sodium-ion cells remain below 1% of installations.", font(12.5), space: 20, line: 5))
body.append(para(h3, font(17, bold: true), space: 8))
body.append(para("2025年，中国动力电池装车量达到 702 GWh，同比增长 38%。磷酸铁锂电池占装车量的 81%，三元电池占 19%。宁德时代与比亚迪合计市场份额约为 67%，行业集中度继续提高。", font(12.5), space: 20, line: 6))

let pageRect = CGRect(x: 0, y: 0, width: 612, height: 792)
let data = NSMutableData()
var box = pageRect
guard let consumer = CGDataConsumer(data: data as CFMutableData),
      let ctx = CGContext(consumer: consumer, mediaBox: &box, [kCGPDFContextTitle: title] as CFDictionary) else { fatalError("no context") }
let setter = CTFramesetterCreateWithAttributedString(body)
ctx.beginPDFPage(nil)
let path = CGPath(rect: pageRect.insetBy(dx: 72, dy: 72), transform: nil)
let frame = CTFramesetterCreateFrame(setter, CFRange(location: 0, length: 0), path, nil)
CTFrameDraw(frame, ctx)
ctx.endPDFPage()
ctx.closePDF()

guard let doc = PDFDocument(data: data as Data), let page = doc.page(at: 0) else { fatalError("no doc") }
// Outline entries located by searching the page text for each heading.
let root = PDFOutline()
for (i, text) in [h1, h2, h3].enumerated() {
    let item = PDFOutline()
    item.label = text
    if let sel = doc.findString(text, withOptions: []).first, let b = sel.pages.first {
        let r = sel.bounds(for: b)
        item.destination = PDFDestination(page: b, at: CGPoint(x: 0, y: r.maxY))
    } else {
        item.destination = PDFDestination(page: page, at: .zero)
    }
    root.insertChild(item, at: i)
}
doc.outlineRoot = root
doc.write(to: out)
print("wrote \(out.path)")
