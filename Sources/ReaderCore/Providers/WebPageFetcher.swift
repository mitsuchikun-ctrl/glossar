import Foundation

// OWNER: Stage 6 Worker 3 (Web pages). URLSession is allowed here (build.sh network_guard, C14).

/// Why a web page couldn't be opened. The app turns each into one calm line.
public enum WebPageError: Error, Equatable, Sendable {
    case badAddress
    case offline
    case cannotConnect
    case timedOut
    case notFound
    case server(Int)
    case tooLarge
    /// Not a web page (and not a PDF): an image, a video, a download.
    case notAPage
    /// The page is a login wall or paywall.
    case needsLogin
    /// Nothing readable was found (web app, endless feed).
    case noArticle
}

/// What the address pointed to.
public enum FetchedPage: Sendable {
    case html(String, finalURL: URL)
    /// A PDF served directly: opened as is.
    case pdf(Data, finalURL: URL)
}

/// Downloads one page the user asked for, then that page's article images. Nothing else: ephemeral session (no
/// cookies, no cache, no credentials), no Referer, a size cap per response, a 20 s timeout per request.
public struct WebPageFetcher: Sendable {
    public init() {}

    static let userAgent = "Mozilla/5.0 (Macintosh; Intel Mac OS X 10_15_7) AppleWebKit/605.1.15 (KHTML, like Gecko) Version/19.0 Safari/605.1.15"

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.httpCookieStorage = nil
        config.httpShouldSetCookies = false
        config.httpCookieAcceptPolicy = .never
        config.urlCache = nil
        config.urlCredentialStorage = nil
        config.requestCachePolicy = .reloadIgnoringLocalAndRemoteCacheData
        config.timeoutIntervalForRequest = 20
        config.timeoutIntervalForResource = 60
        config.waitsForConnectivity = false
        config.httpMaximumConnectionsPerHost = 4
        return URLSession(configuration: config)
    }()

    /// Only http and https addresses; "example.com/x" gets https:// in front.
    public static func normalized(_ text: String) -> URL? {
        var s = text.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !s.isEmpty, !s.contains(" ") else { return nil }
        if !s.lowercased().hasPrefix("http://") && !s.lowercased().hasPrefix("https://") {
            guard !s.contains("://"), s.contains("."), !s.hasPrefix("/") else { return nil }
            s = "https://" + s
        }
        guard let url = URL(string: s) ?? s.addingPercentEncoding(withAllowedCharacters: .urlFragmentAllowed).flatMap(URL.init(string:)),
              let host = url.host(), !host.isEmpty, ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { return nil }
        return url
    }

    public func fetchPage(_ url: URL) async throws -> FetchedPage {
        guard ["http", "https"].contains(url.scheme?.lowercased() ?? "") else { throw WebPageError.badAddress }
        var request = URLRequest(url: url)
        request.httpMethod = "GET"
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("text/html,application/xhtml+xml,application/xml;q=0.9,application/pdf;q=0.8,*/*;q=0.5", forHTTPHeaderField: "Accept")
        request.setValue(Self.acceptLanguage, forHTTPHeaderField: "Accept-Language")
        let (data, response) = try await download(request, cap: WebLimits.maxPDFBytes, htmlCap: WebLimits.maxHTMLBytes)
        let finalURL = response.url ?? url
        let type = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        if type.contains("application/pdf") || data.starts(with: Array("%PDF-".utf8)) { return .pdf(data, finalURL: finalURL) }
        let looksHTML = type.isEmpty || type.contains("html") || type.contains("xml") || type.contains("text/plain")
        guard looksHTML, data.count <= WebLimits.maxHTMLBytes else { throw type.hasPrefix("text/") ? WebPageError.tooLarge : WebPageError.notAPage }
        var text = ArticleCharset.decode(data, contentType: response.value(forHTTPHeaderField: "Content-Type"))
        if type.contains("text/plain") { text = "<pre>" + HTMLText.escape(text) + "</pre>" }
        return .html(text, finalURL: finalURL)
    }

    /// The article's images, at most 4 at a time; each result is nil when that image failed or is too big. Never
    /// throws except for cancellation: a page without some pictures is still worth reading.
    public func fetchImages(_ urls: [URL]) async throws -> [(data: Data, type: String)?] {
        var results = [(data: Data, type: String)?](repeating: nil, count: urls.count)
        var total = 0
        try await withThrowingTaskGroup(of: (Int, (Data, String)?).self) { group in
            var next = 0
            func add() {
                guard next < urls.count else { return }
                let i = next, url = urls[i]
                next += 1
                group.addTask { (i, try await self.fetchImage(url)) }
            }
            for _ in 0..<4 { add() }
            while let (i, result) = try await group.next() {
                if let result, total + result.0.count <= WebLimits.maxTotalImageBytes {
                    total += result.0.count
                    results[i] = (result.0, result.1)
                }
                add()
            }
        }
        return results
    }

    private func fetchImage(_ url: URL) async throws -> (Data, String)? {
        if url.scheme == "data" {
            // data:image/png;base64,....
            let s = url.absoluteString
            guard let comma = s.firstIndex(of: ","), s.lowercased().hasPrefix("data:image/") else { return nil }
            let header = s[s.index(s.startIndex, offsetBy: 5)..<comma]
            let payload = String(s[s.index(after: comma)...])
            let type = String(header.split(separator: ";").first ?? "image/png")
            let data = header.contains("base64") ? Data(base64Encoded: payload.removingPercentEncoding ?? payload) : payload.removingPercentEncoding.map { Data($0.utf8) }
            return data.map { ($0, type) }
        }
        if url.isFileURL {
            guard let data = try? Data(contentsOf: url), data.count <= WebLimits.maxImageBytes else { return nil }
            return (data, Self.sniffImageType(data) ?? "image/" + url.pathExtension.lowercased())
        }
        var request = URLRequest(url: url)
        request.setValue(Self.userAgent, forHTTPHeaderField: "User-Agent")
        request.setValue("image/avif,image/webp,image/png,image/jpeg,image/gif,image/*;q=0.8", forHTTPHeaderField: "Accept")
        do {
            let (data, response) = try await download(request, cap: WebLimits.maxImageBytes, htmlCap: nil)
            let declared = (response.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
            guard let type = Self.sniffImageType(data) ?? (declared.hasPrefix("image/") ? declared : nil) else { return nil }
            return (data, type)
        } catch is CancellationError {
            throw CancellationError()
        } catch {
            return nil
        }
    }

    static func sniffImageType(_ d: Data) -> String? {
        let b = [UInt8](d.prefix(16))
        guard b.count >= 12 else { return nil }
        if b.starts(with: [0xFF, 0xD8, 0xFF]) { return "image/jpeg" }
        if b.starts(with: [0x89, 0x50, 0x4E, 0x47]) { return "image/png" }
        if b.starts(with: Array("GIF8".utf8)) { return "image/gif" }
        if b.starts(with: Array("RIFF".utf8)), Array(b[8..<12]) == Array("WEBP".utf8) { return "image/webp" }
        if Array(b[4..<8]) == Array("ftyp".utf8) { return "image/avif" }
        if let head = String(data: d.prefix(512), encoding: .utf8), head.contains("<svg") { return "image/svg+xml" }
        return nil
    }

    /// GET with a byte cap (checked against Content-Length first, then while reading). HTTP errors → WebPageError.
    private func download(_ request: URLRequest, cap: Int, htmlCap: Int?) async throws -> (Data, HTTPURLResponse) {
        let bytes: URLSession.AsyncBytes
        let response: URLResponse
        do {
            (bytes, response) = try await Self.session.bytes(for: request)
        } catch {
            throw Self.map(error)
        }
        guard let http = response as? HTTPURLResponse else { throw WebPageError.cannotConnect }
        switch http.statusCode {
        case 200..<300: break
        case 401, 403: throw WebPageError.needsLogin
        case 404, 410: throw WebPageError.notFound
        default: throw WebPageError.server(http.statusCode)
        }
        let type = (http.value(forHTTPHeaderField: "Content-Type") ?? "").lowercased()
        let limit = (htmlCap != nil && !type.contains("pdf")) ? htmlCap! : cap
        if http.expectedContentLength > Int64(limit) { throw WebPageError.tooLarge }
        var data = Data()
        if http.expectedContentLength > 0 { data.reserveCapacity(Int(http.expectedContentLength)) }
        do {
            var buffer = [UInt8]()
            buffer.reserveCapacity(65_536)
            for try await byte in bytes {
                buffer.append(byte)
                if buffer.count == 65_536 {
                    data.append(contentsOf: buffer)
                    buffer.removeAll(keepingCapacity: true)
                    if data.count > limit { throw WebPageError.tooLarge }
                    try Task.checkCancellation()
                }
            }
            data.append(contentsOf: buffer)
        } catch let error as WebPageError {
            throw error
        } catch {
            throw Self.map(error)
        }
        guard data.count <= limit else { throw WebPageError.tooLarge }
        return (data, http)
    }

    static func map(_ error: any Error) -> any Error {
        if error is CancellationError { return error }
        guard let e = error as? URLError else { return WebPageError.cannotConnect }
        switch e.code {
        case .cancelled: return CancellationError()
        case .notConnectedToInternet, .networkConnectionLost, .dataNotAllowed, .internationalRoamingOff: return WebPageError.offline
        case .timedOut: return WebPageError.timedOut
        case .unsupportedURL, .badURL: return WebPageError.badAddress
        case .fileDoesNotExist: return WebPageError.notFound
        case .userAuthenticationRequired: return WebPageError.needsLogin
        default: return WebPageError.cannotConnect
        }
    }

    private static var acceptLanguage: String {
        let langs = Locale.preferredLanguages.prefix(3)
        var parts: [String] = []
        for (i, l) in langs.enumerated() { parts.append(i == 0 ? l : "\(l);q=0.\(9 - i)") }
        if !parts.contains(where: { $0.hasPrefix("en") }) { parts.append("en;q=0.5") }
        return parts.joined(separator: ",")
    }
}
