import Foundation
import Testing
@testable import ReaderCore

@Suite struct VisualsTests {
    // MARK: parser

    @Test func visualFencesBecomeVisuals() {
        let text = "Intro\n\n```chart\n{\"series\":[]}\n```\n\n```mermaid\nflowchart LR\nA --> B\n```\n\n```svg\n<svg></svg>\n```\n\n```swift\nlet x = 1\n```"
        let blocks = MarkdownBlocks.parse(text)
        #expect(blocks == [
            .paragraph("Intro"),
            .visual(kind: .chart, source: "{\"series\":[]}"),
            .visual(kind: .mermaid, source: "flowchart LR\nA --> B"),
            .visual(kind: .svg, source: "<svg></svg>"),
            .code("let x = 1"),
        ])
    }

    @Test func fenceNameIsCaseInsensitiveAndPlainFenceStaysCode() {
        #expect(MarkdownBlocks.parse("```Chart\n{}\n```") == [.visual(kind: .chart, source: "{}")])
        #expect(MarkdownBlocks.parse("```\nplain\n```") == [.code("plain")])
        #expect(MarkdownBlocks.parse("```chart\n\n```").isEmpty)
    }

    @Test func unfinishedVisualFenceNeverShowsHalfAPicture() {
        let partial = "Here:\n\n```chart\n{\"type\":\"bar\",\"series\":[{\"na"
        #expect(MarkdownBlocks.parse(partial) == [.paragraph("Here:"), .visual(kind: .chart, source: "")])
        // The opening line itself is held back until its newline arrives.
        #expect(MarkdownBlocks.streamingPrefix("Here:\n\n```cha") == "Here:\n\n")
        // An unfinished ordinary fence still streams as code.
        #expect(MarkdownBlocks.parse("```swift\nlet x") == [.code("let x")])
    }

    @Test func mermaidSurvivesTheAnswerParser() {
        let raw = "Flow.\n\n```mermaid\nflowchart LR\nA[Start] --> B(Step)\nB -- yes --> C{Check}\n```\n\nFigure 1."
        let parsed = AnswerParser.parse(raw, isComplete: true)
        let joined = parsed.segments.compactMap { if case .text(let t) = $0 { t } else { nil } }.joined()
        #expect(MarkdownBlocks.parse(joined).contains { if case .visual(.mermaid, _) = $0 { true } else { false } })
    }

    // MARK: chart JSON

    @Test func validChartDecodes() throws {
        let json = #"{"type":"bar","title":"Share, 2025","unit":"%","series":[{"name":"2025","points":[{"x":"China","y":62},{"x":"Europe","y":17.5}]}]}"#
        let spec = try #require(ChartSpec.decode(json))
        #expect(spec.kind == .bar && spec.title == "Share, 2025" && spec.unit == "%")
        #expect(spec.series.count == 1 && spec.series[0].points == [.init(x: "China", y: 62), .init(x: "Europe", y: 17.5)])
    }

    @Test func chartDecodingIsLenientAboutSmallSlips() throws {
        let spec = try #require(ChartSpec.decode(#"{"series":[{"points":[{"x":2024,"y":"3.5"}]}]}"#))
        #expect(spec.kind == .bar && spec.series[0].points == [.init(x: "2024", y: 3.5)])
    }

    @Test func invalidChartsAreRejected() {
        for bad in ["", "not json", "[]", #"{"type":"radar","series":[{"points":[{"x":"a","y":1}]}]}"#,
                    #"{"type":"bar"}"#, #"{"type":"bar","series":[]}"#, #"{"series":[{"points":[]}]}"#,
                    #"{"series":[{"points":[{"x":"a","y":"many"}]}]}"#, #"{"series":[{"points":[{"x":"a","y":true}]}]}"#,
                    #"{"series":[{"points":[{"x":"a"}]}]}"#] {
            #expect(ChartSpec.decode(bad) == nil, "should reject: \(bad)")
        }
    }

    @Test func numberFormattingKeepsExactValues() {
        #expect(ChartSpec.formatNumber(62) == "62" && ChartSpec.formatNumber(1187) == "1187")
        #expect(ChartSpec.formatNumber(17.5) == "17.5" && ChartSpec.formatNumber(0.25) == "0.25")
    }

    // MARK: mermaid subset

    @Test func flowchartSubsetParses() throws {
        let g = try #require(MermaidGraph.parse("flowchart LR\nA[Start] --> B(Step)\nB -- yes --> C{Check}\nC -->|no| A; C --> D"))
        #expect(g.direction == .leftToRight)
        #expect(g.nodes.map(\.id) == ["A", "B", "C", "D"])
        #expect(g.nodes[0].shape == .rect && g.nodes[1].shape == .rounded && g.nodes[2].shape == .diamond)
        #expect(g.nodes[0].label == "Start" && g.nodes[3].label == "D")
        #expect(g.edges.map(\.label) == [nil, "yes", "no", nil])
        #expect(g.edges.map(\.to) == ["B", "C", "A", "D"])
    }

    @Test func chainsAndTopDown() throws {
        let g = try #require(MermaidGraph.parse("graph TD\n%% note\nA[One] --> B[Two] --> C[Three]"))
        #expect(g.direction == .topDown && g.edges.count == 2)
        #expect(g.layers() == [["A"], ["B"], ["C"]])
    }

    @Test func unsupportedMermaidIsRejected() {
        for bad in ["", "sequenceDiagram\nA->>B: hi", "flowchart LR\nA --- B", "flowchart BT\nA --> B", "flowchart LR\nsubgraph x\nA --> B\nend",
                    "flowchart LR\nA[open --> B", "flowchart LR\nA[[sub]] --> B", "pie title x\n\"a\": 1"] {
            #expect(MermaidGraph.parse(bad) == nil, "should reject: \(bad)")
        }
    }

    @Test func layersHandleBranchesAndCycles() throws {
        let g = try #require(MermaidGraph.parse("flowchart LR\nA --> B\nA --> C\nB --> D\nC --> D\nD --> A"))
        #expect(g.layers() == [["A"], ["B", "C"], ["D"]])
    }

    // MARK: SVG sanitizer

    @Test func sanitizerStripsActiveContent() throws {
        let dirty = """
        <?xml version="1.0"?><svg viewBox="0 0 200 100" xmlns="http://www.w3.org/2000/svg" onload="evil()">
        <script>alert(1)</script><style>@import url(http://x.test/a.css);</style>
        <rect width="10" height="10" onclick='bad()' fill="url(http://x.test/p)"/>
        <image href="https://x.test/a.png"/><a xlink:href="javascript:alert(1)"><circle r="3"/></a>
        <foreignObject><div>hi</div></foreignObject><use href="#ok"/><circle fill="url(#grad)" r="2"/>
        </svg>
        """
        let clean = try #require(SVGSanitizer.sanitize(dirty)).lowercased()
        for banned in ["<script", "onload", "onclick", "x.test", "javascript", "foreignobject", "<style", "xml version"] {
            #expect(!clean.contains(banned), "still contains \(banned)")
        }
        #expect(clean.contains("href=\"#ok\"") && clean.contains("url(#grad)") && clean.contains("<circle"))
    }

    @Test func sanitizerRejectsNonSVG() {
        #expect(SVGSanitizer.sanitize("<div>hi</div>") == nil)
        #expect(SVGSanitizer.sanitize("<svg></svg><svg></svg>") == nil)
        #expect(SVGSanitizer.sanitize("") == nil)
    }

    @Test func intrinsicSizeFromViewBoxOrSize() {
        #expect(SVGSanitizer.intrinsicSize("<svg viewBox=\"0 0 200 100\"></svg>")?.width == 200)
        let s = SVGSanitizer.intrinsicSize("<svg width=\"300px\" height=\"150\"></svg>")
        #expect(s?.width == 300 && s?.height == 150)
        #expect(SVGSanitizer.intrinsicSize("<svg></svg>") == nil)
    }

    // MARK: prompts and demo

    @Test func promptsMentionPicturesOnlyForAnswers() {
        for rules in [AnswerRuleStyle.full, .short] {
            let ask = Prompts.system(kind: .ask, language: .english, translateTo: .chinese, rules: rules)
            #expect(ask.contains("```chart") && ask.contains("```mermaid") && ask.contains("```svg"))
            let tr = Prompts.system(kind: .translate, language: .english, translateTo: .chinese, rules: rules)
            #expect(!tr.contains("```chart"))
        }
    }

    @Test func demoDrawsChartAndDiagram() throws {
        for chinese in [false, true] {
            let chart = try #require(DemoProvider.pictureAnswer(question: chinese ? "请画图" : "draw the shares", chinese: chinese))
            let blocks = MarkdownBlocks.parse(chart)
            guard case .visual(.chart, let src)? = blocks.first(where: { if case .visual = $0 { true } else { false } }) else {
                Issue.record("no chart block"); return
            }
            let spec = try #require(ChartSpec.decode(src))
            #expect(spec.series[0].points.map(\.y) == [62, 17, 11])
            let flow = try #require(DemoProvider.pictureAnswer(question: chinese ? "画个流程" : "a diagram please", chinese: chinese))
            guard case .visual(.mermaid, let m)? = MarkdownBlocks.parse(flow).first(where: { if case .visual = $0 { true } else { false } }) else {
                Issue.record("no mermaid block"); return
            }
            #expect(MermaidGraph.parse(m) != nil)
        }
        #expect(DemoProvider.pictureAnswer(question: "what is LFP?", chinese: false) == nil)
    }
}
