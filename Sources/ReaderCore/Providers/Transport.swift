import Foundation

/// The only file in the package that talks to URLSession (build.sh guards this, C14).
public protocol StreamTransport: Sendable {
    /// Opens the request and returns the HTTP status with the response body as lines.
    func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>)
    func data(_ request: URLRequest) async throws -> (status: Int, body: Data)
}

public struct URLSessionTransport: StreamTransport {
    public init() {}

    private static let session: URLSession = {
        let config = URLSessionConfiguration.ephemeral
        config.waitsForConnectivity = false
        config.requestCachePolicy = .reloadIgnoringLocalCacheData
        return URLSession(configuration: config)
    }()

    public func open(_ request: URLRequest) async throws -> (status: Int, lines: AsyncThrowingStream<String, any Error>) {
        let (bytes, response) = try await Self.session.bytes(for: request)
        let status = (response as? HTTPURLResponse)?.statusCode ?? 0
        let lines = AsyncThrowingStream<String, any Error> { continuation in
            let task = Task {
                do {
                    for try await line in bytes.lines { continuation.yield(line) }
                    continuation.finish()
                } catch {
                    continuation.finish(throwing: error)
                }
            }
            continuation.onTermination = { _ in task.cancel() }
        }
        return (status, lines)
    }

    public func data(_ request: URLRequest) async throws -> (status: Int, body: Data) {
        let (data, response) = try await Self.session.data(for: request)
        return ((response as? HTTPURLResponse)?.statusCode ?? 0, data)
    }
}

enum ProviderHTTP {
    /// First ~2 KB of an error response body.
    static func errorBody(_ lines: AsyncThrowingStream<String, any Error>) async -> String {
        var body = ""
        do {
            for try await line in lines {
                body += line + "\n"
                if body.count > 2_048 { break }
            }
        } catch {}
        return body
    }

    static func mapTransport(_ error: any Error, kind: ProviderKind) -> any Error {
        if error is CancellationError { return error }
        if let urlError = error as? URLError {
            if urlError.code == .cancelled { return CancellationError() }
            return ReaderError.from(urlError: urlError, kind: kind)
        }
        return error
    }
}
