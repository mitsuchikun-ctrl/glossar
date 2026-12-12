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
            if quote.contains("seven to nine hours") {
                return "睡眠不只是休息。我们睡觉时，大脑仍在工作：它会整理一天的经历，强化一部分记忆，并让另一些记忆淡去。多数成年人每晚需要大约七到九小时的睡眠。"
            }
            if quote.contains("Deep sleep") {
                return "睡眠会以大约 90 分钟为一个周期，依次经历浅睡眠、深度睡眠和快速眼动（REM）睡眠。深度睡眠与事实和事件的存储有关，而 REM 睡眠与情绪记忆以及观点之间的新联系有关。复习材料后再睡觉，通常比熬夜学习效果更好。"
            }
            if quote.contains("深度睡眠") {
                return "Sleep is not just rest. Deep sleep helps consolidate memories of facts and events, while REM sleep is linked to emotional memory and creative association. Most adults need seven to nine hours of sleep a night, and a regular routine helps more than an occasional lie-in."
            }
            return chinese ? "（演示）这是示例译文。选中示例 PDF 里的段落可以看到完整的演示翻译。"
                           : "(Demo) This is a sample translation. Select a paragraph in the sample PDF to see a full demo translation."
        case .explain:
            if quote.contains("Deep sleep") {
                return chinese
                    ? "**简单说**：深度睡眠帮你记住事实和事件，REM 睡眠帮你记住情绪、联想新想法，所以两种都需要。\n\n文中写道 [[p.1: Deep sleep is linked to the storage of facts and events]]，而 REM 睡眠与情绪记忆有关。复习后再睡觉，通常比熬夜更有效。\n\n<memory>\n- [p.1] 深度睡眠与事实和事件的存储有关\n- [p.1] REM 睡眠与情绪记忆和新联想有关\n</memory>"
                    : "**In short:** deep sleep helps you keep facts and events, and REM sleep helps with emotions and new connections, so you need both.\n\nThe text says [[p.1: Deep sleep is linked to the storage of facts and events]], while REM sleep is linked to emotional memory. Reviewing and then sleeping usually beats staying up to study.\n\n<memory>\n- [p.1] Deep sleep is linked to storing facts and events\n- [p.1] REM sleep is linked to emotional memory and new connections\n</memory>"
            }
            if quote.contains("深度睡眠") {
                return chinese
                    ? "**简单说**：这段话说明深度睡眠和快速眼动睡眠各自帮助哪类记忆，并建议作息规律。\n\n文中写道 [[第2页：深度睡眠有助于巩固事实和事件的记忆]]，也就是说睡够深度睡眠，白天学到的内容才容易记住。\n\n<memory>\n- [p.2] 深度睡眠有助于巩固事实和事件的记忆\n- [p.2] 规律的作息比偶尔补觉更有帮助\n</memory>"
                    : "**In short:** the paragraph says which kind of sleep helps which kind of memory, and that a regular routine matters.\n\nThe text states [[p.2: 深度睡眠有助于巩固事实和事件的记忆]]: enough deep sleep makes what you learned in the day easier to keep.\n\n<memory>\n- [p.2] Deep sleep helps consolidate memories of facts and events\n- [p.2] A regular routine helps more than an occasional lie-in\n</memory>"
            }
            return chinese
                ? "**简单说**：这段话说明睡眠不只是休息，大脑在睡觉时会整理白天的记忆，并给出成年人的建议睡眠时间。\n\n原文是 [[p.1: Most adults need about seven to nine hours of sleep each night.]] 在此期间，大脑会强化一些记忆，让另一些淡去。\n\n**文中涉及的概念**\n- **REM 睡眠**：快速眼动睡眠，梦多发生在这一阶段。\n- **深度睡眠**：睡得最沉的阶段，身体和大脑得到恢复。\n- **记忆巩固**：把新学到的内容变成长期记忆的过程，见第 2 节。\n\n<memory>\n- [p.1] 成年人每晚大约需要 7 到 9 小时睡眠\n- [p.1] 睡觉时大脑会强化一些记忆，让另一些淡去\n</memory>"
                : "**In short:** the passage says sleep is more than rest: the brain sorts the day's memories while you sleep, and it gives the usual amount adults need.\n\nThe source sentence is [[p.1: Most adults need about seven to nine hours of sleep each night.]] During that time the brain strengthens some memories and lets others fade.\n\n**Terms it relies on**\n- **REM sleep:** rapid-eye-movement sleep, when most dreaming happens.\n- **Deep sleep:** the heaviest stage of sleep, when the body and brain recover.\n- **Memory consolidation:** turning new learning into lasting memory, see section 2.\n\n<memory>\n- [p.1] Adults need about 7 to 9 hours of sleep a night\n- [p.1] During sleep the brain strengthens some memories and lets others fade\n</memory>"
        case .ask:
            if let picture = pictureAnswer(question: request.question, chinese: chinese) { return picture }
            // One correct quote and one deliberately wrong one (it is not in the sample PDF), to show the honesty check.
            return chinese
                ? "（演示）示例文章说 [[p.1: While we sleep, the brain keeps working]]，所以睡眠对记忆很重要。\n\n另一句 [[p.1: Dreams are the only time memories are stored.]] 是演示故意写错的引用，文件里没有这句话，所以它没有链接。\n\n连接真实模型后，回答会结合文档的标题、目录和选中文字附近的内容。\n\n<memory>\n- [p.1] 睡觉时大脑仍在工作\n- 用户在问做梦和记忆的关系\n</memory>"
                : "(Demo) The sample text says [[p.1: While we sleep, the brain keeps working]], so sleep matters for memory.\n\nThe other sentence, [[p.1: Dreams are the only time memories are stored.]], is a deliberately wrong quote: the file doesn't say it, so it has no link.\n\nWith a real model connected, the answer uses the document's title, outline and the text around your selection.\n\n<memory>\n- [p.1] The brain keeps working during sleep\n- The user is asking how dreaming relates to memory\n</memory>"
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

    /// Pictures demo: "draw / chart / 画图" gets a chart of the Sample.pdf sleep needs, "diagram / 流程" a small flowchart.
    static func pictureAnswer(question: String, chinese: Bool) -> String? {
        let q = question.lowercased()
        if ["diagram", "flowchart", "flow chart", "流程", "示意", "关系图"].contains(where: q.contains) {
            return chinese
                ? "示例文章里睡眠阶段与记忆的关系大致如下。\n\n```mermaid\nflowchart LR\nA[睡眠周期 约 90 分钟] --> B{哪个阶段?}\nB -- 深度睡眠 --> C(事实和事件的记忆)\nB -- REM 睡眠 --> D(情绪记忆和新联想)\nC --> E[白天学的内容更牢]\nD --> F[想法之间的联系更多]\n```\n\n图：睡眠阶段与记忆（第 1 页）。"
                : "Here is how the sample text links sleep stages and memory.\n\n```mermaid\nflowchart LR\nA[Sleep cycle, about 90 min] --> B{Which stage?}\nB -- Deep sleep --> C(Facts and events)\nB -- REM sleep --> D(Emotional memory, new links)\nC --> E[Daytime learning sticks]\nD --> F[More connections between ideas]\n```\n\nFigure: sleep stages and memory (p.1)."
        }
        if ["draw", "chart", "graph", "plot", "画", "图表", "绘图", "作图", "图示"].contains(where: q.contains) {
            return chinese
                ? "不同年龄段建议睡眠时间的下限如下。\n\n```chart\n{\"type\":\"bar\",\"title\":\"建议睡眠时间（下限）\",\"unit\":\"小时\",\"series\":[{\"name\":\"下限\",\"points\":[{\"x\":\"儿童\",\"y\":9},{\"x\":\"青少年\",\"y\":8},{\"x\":\"成年人\",\"y\":7}]}]}\n```\n\n图：各年龄段建议睡眠时间的下限（第 2 页）。"
                : "Here is the lower end of the recommended sleep for each age group.\n\n```chart\n{\"type\":\"bar\",\"title\":\"Recommended sleep, lower end\",\"unit\":\"hours\",\"series\":[{\"name\":\"Lower end\",\"points\":[{\"x\":\"Children\",\"y\":9},{\"x\":\"Teenagers\",\"y\":8},{\"x\":\"Adults\",\"y\":7}]}]}\n```\n\nFigure: lower end of recommended sleep by age group (p.2)."
        }
        return nil
    }
}
