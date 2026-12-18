import Foundation

/// Tells apart why a command-line AI app failed, from the text it printed. The wording isn't documented, so this
/// is loose on purpose; anything unmatched stays as it was.
public enum ToolFailure {
    /// A dropped connection: the app could not reach its server (often a VPN or proxy problem). Worth one
    /// automatic retry.
    public static func isNetworkDrop(_ text: String) -> Bool {
        let lower = text.lowercased()
        if lower.range(of: "\\beof\\b", options: .regularExpression) != nil { return true }
        let words = ["connection reset", "connection refused", "connection closed", "connection was reset",
                     "broken pipe", "i/o timeout", "timed out", "timeout awaiting", "tls handshake", "no such host",
                     "network is unreachable", "network error", "fetch failed", "econnreset", "etimedout",
                     "enotfound", "econnrefused", "eligibility check failed", "unable to connect", "could not connect",
                     "failed to connect", "socket hang up", "dial tcp"]
        return words.contains { lower.contains($0) }
    }

    /// The app wants an account first (so Glossar starts its sign-in).
    public static func looksLikeSignInNeeded(_ text: String) -> Bool {
        let lower = text.lowercased()
        return ["not logged in", "not signed in", "please log in", "please sign in", "please login", "/login",
                "login required", "sign in required", "not authenticated", "unauthenticated", "unauthorized",
                "authentication required", "authentication failed", "invalid api key", "no credentials", "401",
                "auth login"].contains { lower.contains($0) }
    }

    /// `.other` text that is really a dropped connection becomes the plain "couldn't reach its server" error.
    public static func refine(_ error: ReaderError, appName: String) -> ReaderError {
        if case .other(let detail) = error, isNetworkDrop(detail) { return .toolCouldntReachServer(appName) }
        return error
    }

    /// agy's one JSON answer: a reply that only says a plan file was written is not an answer, and a failed run's
    /// JSON is never shown raw. Throws the plain error; returns normally for an ordinary answer.
    public static func checkAgyReply(_ output: String, appName: String) throws {
        let trimmed = output.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let data = trimmed.data(using: .utf8),
              let json = try? JSONSerialization.jsonObject(with: data) as? [String: Any] else { return }
        let status = (json["status"] as? String)?.uppercased()
        let response = json["response"] as? String ?? ""
        if let status, status != "SUCCESS" {
            let detail = [json["error"] as? String, (json["error"] as? [String: Any])?["message"] as? String,
                          json["message"] as? String, response].compactMap { $0 }.joined(separator: " ")
            if isNetworkDrop(detail) || detail.isEmpty { throw ReaderError.toolCouldntReachServer(appName) }
            throw refine(SubscriptionErrors.map(detail, kind: .geminiAgy, model: ""), appName: appName)
        }
        if isPlanFileReply(response) { throw ReaderError.emptyAnswer }
    }

    /// "I have created the implementation plan in implementation_plan.md…": agy in plan mode wrote its plan file
    /// instead of answering.
    public static func isPlanFileReply(_ response: String) -> Bool {
        let lower = response.lowercased()
        return lower.contains("implementation_plan") || (lower.contains("implementation plan") && lower.contains("approve"))
    }
}
