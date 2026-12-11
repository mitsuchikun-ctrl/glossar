import Foundation

/// Canned, offline provider for `--demo` (C5). `/err <case>` raises each error so the sidebar copy
/// can be reviewed: nokey, badkey, rate, busy, offline, server, model, long, timeout, length, other.
/// `/think …` sends a longer thinking phase before the answer. Explain/Ask answers use the real markup
/// (`[[p.1: …]]` quotes that exist in Resources/Sample.pdf, one deliberately wrong quote, a `<memory>` block).
public struct DemoProvider: ModelProvider {
    public var chunkDelay: Duration
    /// Silence before an Ask answer starts to think, so "Waiting for <model>…" (shown after 2 s) can be seen.
    public var askWait: Duration

    public init(chunkDelay: Duration = .milliseconds(22), askWait: Duration = .milliseconds(2_400)) {
        self.chunkDelay = chunkDelay
        self.askWait = askWait
    }

    public static let errorCases = ["nokey", "badkey", "rate", "busy", "offline", "server", "model", "long", "timeout", "length", "other"]

    public static func error(forCase name: String) -> ReaderError {
        switch name.lowercased() {
        case "nokey": .noAPIKey
        case "badkey": .badAPIKey
        case "rate", "ratelimit": .rateLimited
        case "busy", "overloaded": .overloaded
        case "offline", "network": .noNetwork
        case "server": .serverNotRunning(.lmStudio)
        case "model": .modelNotLoaded("qwen3-8b", .lmStudio)
        case "long", "context": .contextTooLong
        case "timeout": .timeout
        case "length": .ranOutWhileThinking
        default: .other("demo error")
        }
    }

    public func stream(_ request: ModelRequest) -> AsyncThrowingStream<StreamEvent, any Error> {
        let delay = chunkDelay
        let text = Self.answer(for: request)
        let failure = Self.failure(for: request)
        let thinking = Self.thinking(for: request)
        let wait = request.kind == .ask && failure == nil ? askWait : .zero
        return AsyncThrowingStream { continuation in
            let task = Task {
                do {
                    try await Task.sleep(for: .milliseconds(350) + wait) // the "first word" pause, so the spinner is visible
                    if let failure { throw failure }
                    for piece in thinking.pieces {
                        try Task.checkCancellation()
                        continuation.yield(.thinking(piece))
                        try await Task.sleep(for: delay < .milliseconds(10) ? .milliseconds(1) : thinking.pause)
                    }
                    for piece in Self.chunks(of: text) {
                        try Task.checkCancellation()
                        continuation.yield(.text(piece))
                        try await Task.sleep(for: delay)
                    }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error is CancellationError ? CancellationError() : error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
    }

    public func listModels() async throws -> [String] { ["demo-model"] }

    static func failure(for request: ModelRequest) -> ReaderError? {
        let q = request.question.trimmingCharacters(in: .whitespaces)
        guard q.hasPrefix("/err") else { return nil }
        let name = q.dropFirst(4).trimmingCharacters(in: .whitespaces)
        return error(forCase: name.isEmpty ? "other" : name)
    }

    /// Reasoning events before the text: short for questions, long for `/think`, none for Translate / Explain.
    static func thinking(for request: ModelRequest) -> (pieces: [String], pause: Duration) {
        let q = request.question.trimmingCharacters(in: .whitespaces)
        let chinese = request.system.contains("Simplified Chinese")
        if q.hasPrefix("/think") {
            if chinese {
                return (["先读一遍问题。", "查看这段文字和它前后的内容。", "对照页面核对数字。", "再对照会话里已有的记忆。",
                         "选出要引用的句子。", "起草一个简短的回答。", "检查引用是否逐字一致。", "快好了。"], .milliseconds(260))
            }
            return (["Reading the question. ", "Looking at the passage and the text around it. ", "Checking the numbers against the page. ",
                     "Comparing with what the session already knows. ", "Choosing which sentence to quote. ",
                     "Drafting a short answer. ", "Checking the quote is exact. ", "Almost there. "], .milliseconds(260))
        }
        if request.kind == .ask, !q.hasPrefix("/err") {
            if chinese { return (["先读一遍问题。", "在页面里找相关内容。", "起草回答。"], .milliseconds(900)) }
            return (["Reading the question. ", "Looking for it on the page. ", "Drafting. "], .milliseconds(900))
        }
        return ([], .zero)
    }

    static func chunks(of text: String) -> [String] {
        var out: [String] = []
        var current = ""
        for ch in text {
            current.append(ch)
            if current.count >= 3 || ch == "\n" || ch == " " { out.append(current); current = "" }
        }
        if !current.isEmpty { out.append(current) }
        return out
    }

    static func answer(for request: ModelRequest) -> String {
        let quote = request.quote ?? ""
        let chinese = request.system.contains("Simplified Chinese")
        if !request.images.isEmpty, request.kind != .translate { return boxAnswer(for: request, chinese: chinese) }
        switch request.kind {
        case .translate:
            if quote.contains("1,187 GWh") {
                return "2025年，全球电动汽车电池装车量达到 1,187 GWh，同比增长 31%。中国约占总量的 62%，其次是欧洲（17%）和北美（11%）。磷酸铁锂（LFP）电池目前为一半以上的新电池包提供动力。"
            }
            if quote.contains("20% less") {
                return "磷酸铁锂（LFP）电芯每千瓦时的成本比镍钴锰（NCM）电芯低约 20%，但每公斤储存的能量更少。因此，汽车制造商将 NCM 保留给长续航车型，并将大众市场车型转向 LFP。钠离子电池在装车量中仍不足 1%。"
            }
            if quote.contains("702 GWh") {
                return "In 2025, China's power-battery installations reached 702 GWh, up 38% year on year. Lithium iron phosphate batteries made up 81% of installations and ternary (NCM/NCA) batteries 19%. CATL and BYD together held about 67% of the market, and industry concentration kept rising."
            }
            return chinese ? "（演示）这是示例译文。选中示例 PDF 里的段落可以看到完整的演示翻译。"
                           : "(Demo) This is a sample translation. Select a paragraph in the sample PDF to see a full demo translation."
        case .explain:
            if quote.contains("20% less") {
                return chinese
                    ? "**简单说**：LFP 电池更便宜但更“重”，NCM 更贵但续航更长，所以车企按车型定位来选。\n\n文中写道 [[p.1: Lithium iron phosphate (LFP) cells cost about 20% less per kilowatt-hour than nickel-cobalt-manganese (NCM) cells]]，但每公斤储存的能量更少。钠离子电池占比仍不到 1%。\n\n<memory>\n- [p.1] LFP 每 kWh 成本比 NCM 低约 20%，但能量密度更低\n- [p.1] 钠离子电池装车量占比不到 1%\n</memory>"
                    : "**In short:** LFP cells are cheaper but heavier for the same energy; NCM costs more and goes further, so carmakers pick by model.\n\nThe report says [[p.1: Lithium iron phosphate (LFP) cells cost about 20% less per kilowatt-hour than nickel-cobalt-manganese (NCM) cells]], but they store less energy per kilogram. Sodium-ion is still under 1% of installations.\n\n<memory>\n- [p.1] LFP costs about 20% less per kWh than NCM but has lower energy density\n- [p.1] Sodium-ion is under 1% of installations\n</memory>"
            }
            if quote.contains("702 GWh") {
                return chinese
                    ? "**简单说**：这是 2025 年中国动力电池装车量，以及按技术路线和企业的拆分。\n\n报告给出 [[第1页：磷酸铁锂电池占装车量的 81%，三元电池占 19%]]，也就是说磷酸铁锂已是绝对主流。\n\n<memory>\n- [p.1] 2025 年中国动力电池装车量 702 GWh，同比 +38%\n- [p.1] 磷酸铁锂占 81%，三元占 19%\n</memory>"
                    : "**In short:** China's 2025 power-battery installations, split by chemistry and by maker.\n\nThe report states [[p.1: 磷酸铁锂电池占装车量的 81%，三元电池占 19%]]: LFP is now the clear mainstream.\n\n<memory>\n- [p.1] China 2025 power-battery installations: 702 GWh, +38% YoY\n- [p.1] LFP 81%, ternary 19%\n</memory>"
            }
            return chinese
                ? "**简单说**：这段话给出 2025 年全球电动汽车电池的年度总量，并拆分各地区的占比。\n\n原文是 [[p.1: Global electric-vehicle battery installations reached 1,187 GWh in 2025, up 31% from the year before.]] 其中中国约占 62%。\n\n**文中涉及的概念**\n- **GWh**：电池装车量的常用单位，1 GWh = 100 万 kWh。\n- **同比**：与上一年同期相比的变化。\n- **LFP / NCM**：两种主流电池化学体系，见第 2 节。\n\n<memory>\n- [p.1] 2025 年全球电动车电池装车量 1,187 GWh，同比 +31%\n- [p.1] 地区占比：中国 62%，欧洲 17%，北美 11%\n</memory>"
                : "**In short:** the passage gives the yearly total of EV battery installations and splits it by region.\n\nThe source sentence is [[p.1: Global electric-vehicle battery installations reached 1,187 GWh in 2025, up 31% from the year before.]] China is about 62% of it.\n\n**Terms it relies on**\n- **GWh:** the usual unit for battery installations; 1 GWh = one million kWh.\n- **YoY:** change versus the same period a year earlier.\n- **LFP / NCM:** the two mainstream chemistries, see section 2.\n\n<memory>\n- [p.1] 2025 global EV battery installations: 1,187 GWh, +31% YoY\n- [p.1] Regional share: China 62%, Europe 17%, North America 11%\n</memory>"
        case .ask:
            if let picture = pictureAnswer(question: request.question, chinese: chinese) { return picture }
            // One correct quote and one deliberately wrong one (it is not in the sample PDF), to show the honesty check.
            return chinese
                ? "（演示）示例报告说 [[p.1: Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs.]]，所以 LFP 是主流。\n\n另一句 [[p.1: Sodium-ion cells overtook LFP in 2025.]] 是演示故意写错的引用，文件里没有这句话，所以它没有链接。\n\n连接真实模型后，回答会结合文档的标题、目录和选中文字附近的内容。\n\n<memory>\n- [p.1] LFP 占新电池包的一半以上\n- 用户在问 LFP 和钠离子电池的关系\n</memory>"
                : "(Demo) The sample report says [[p.1: Lithium iron phosphate (LFP) chemistry now powers more than half of all new battery packs.]], so LFP is the mainstream.\n\nThe other sentence, [[p.1: Sodium-ion cells overtook LFP in 2025.]], is a deliberately wrong quote: the file doesn't say it, so it has no link.\n\nWith a real model connected, the answer uses the document's title, outline and the text around your selection.\n\n<memory>\n- [p.1] LFP powers more than half of new battery packs\n- The user is asking how LFP relates to sodium-ion\n</memory>"
        }
    }

    /// Box and ask demo: the model "saw" the boxed area. Names the page (read from the picture's description) and
    /// quotes a sentence of the box text, which is verbatim from the page so the quote check passes.
    static func boxAnswer(for request: ModelRequest, chinese: Bool) -> String {
        let description = request.images.first?.description ?? ""
        var page = 1
        if let range = description.range(of: #"(?i)page\s+(\d+)"#, options: .regularExpression),
           let n = Int(description[range].filter(\.isNumber)) { page = max(1, n) }
        let words = (request.quote ?? "").split(whereSeparator: \.isWhitespace).joined(separator: " ")
        var sentence = words
        if let end = words.firstIndex(where: { ".。!?".contains($0) }) { sentence = String(words[...end]) }
        if sentence.count > 140 { sentence = String(sentence.prefix(140)) }
        guard sentence.count >= 8 else {
            return chinese ? "（演示）我看到了你框选的区域（第 \(page) 页），但里面没有可识别的文字。连接真实模型后，它会直接读图回答。"
                           : "(Demo) I can see the area you boxed on page \(page), but there is no readable text inside it. With a real model connected, it reads the picture directly."
        }
        return chinese
            ? "（演示）你框选的区域在第 \(page) 页，我看到了这张图。里面写着 [[第\(page)页：\(sentence)]]\n\n连接真实模型后，它会结合图像和区域内的文字来回答你的问题。"
            : "(Demo) The area you boxed is on page \(page), and I can see the picture. It says [[p.\(page): \(sentence)]]\n\nWith a real model connected, it answers from the picture and the text inside the box."
    }

    /// Pictures demo: "draw / chart / 画图" gets a chart of the Sample.pdf regional shares, "diagram / 流程" a small flowchart.
    static func pictureAnswer(question: String, chinese: Bool) -> String? {
        let q = question.lowercased()
        if ["diagram", "flowchart", "flow chart", "流程", "示意", "关系图"].contains(where: q.contains) {
            return chinese
                ? "示例报告里 LFP 和 NCM 的取舍大致如下。\n\n```mermaid\nflowchart LR\nA[电池化学体系] --> B{优先考虑?}\nB -- 成本更低 --> C(LFP：每 kWh 约低 20%)\nB -- 续航更长 --> D(NCM：每公斤能量更多)\nC --> E[大众市场车型]\nD --> F[长续航车型]\n```\n\n图：LFP 与 NCM 的选择（第 1 页）。"
                : "Here is how the sample report frames the LFP and NCM choice.\n\n```mermaid\nflowchart LR\nA[Battery chemistry] --> B{Priority?}\nB -- Lower cost --> C(LFP: about 20% less per kWh)\nB -- Longer range --> D(NCM: more energy per kg)\nC --> E[Mass-market models]\nD --> F[Long-range models]\n```\n\nFigure: choosing between LFP and NCM (p.1)."
        }
        if ["draw", "chart", "graph", "plot", "画", "图表", "绘图", "作图", "图示"].contains(where: q.contains) {
            return chinese
                ? "2025 年全球电动汽车电池装车量的地区占比如下。\n\n```chart\n{\"type\":\"bar\",\"title\":\"2025 年装车量地区占比\",\"unit\":\"%\",\"series\":[{\"name\":\"2025\",\"points\":[{\"x\":\"中国\",\"y\":62},{\"x\":\"欧洲\",\"y\":17},{\"x\":\"北美\",\"y\":11}]}]}\n```\n\n图：2025 年电池装车量地区占比（第 1 页）。"
                : "Here are the 2025 regional shares of EV battery installations.\n\n```chart\n{\"type\":\"bar\",\"title\":\"Share of installations, 2025\",\"unit\":\"%\",\"series\":[{\"name\":\"2025\",\"points\":[{\"x\":\"China\",\"y\":62},{\"x\":\"Europe\",\"y\":17},{\"x\":\"North America\",\"y\":11}]}]}\n```\n\nFigure: regional share of EV battery installations in 2025 (p.1)."
        }
        return nil
    }
}
