import Foundation
import SystemConfiguration

/// The proxy macOS itself uses (System Settings → Network → Proxies, whatever app or VPN set it). A Mac app opened
/// from the Dock doesn't inherit the proxy variables of the user's shell, so a command-line AI app started by
/// Glossar would connect directly and be cut off. `environment(existing:)` turns the system proxy into the
/// variables such programs read. Nothing for the user to set up.
public struct SystemProxy: Sendable, Equatable {
    public struct Endpoint: Sendable, Equatable {
        public var host: String
        public var port: Int
        public init(host: String, port: Int) { self.host = host; self.port = port }
    }

    public var https: Endpoint?
    public var http: Endpoint?
    public var socks: Endpoint?
    /// The "Bypass proxy settings for these hosts" list.
    public var exceptions: [String]

    public init(https: Endpoint? = nil, http: Endpoint? = nil, socks: Endpoint? = nil, exceptions: [String] = []) {
        self.https = https
        self.http = http
        self.socks = socks
        self.exceptions = exceptions
    }

    /// From the dictionary `SCDynamicStoreCopyProxies` returns (keys `HTTPSEnable`, `HTTPSProxy`, `HTTPSPort`, …).
    public init(dictionary: [String: Any]) {
        func endpoint(_ prefix: String) -> Endpoint? {
            guard Self.flag(dictionary["\(prefix)Enable"]),
                  let host = (dictionary["\(prefix)Proxy"] as? String)?.trimmingCharacters(in: .whitespaces), !host.isEmpty,
                  let port = (dictionary["\(prefix)Port"] as? NSNumber)?.intValue ?? Int(dictionary["\(prefix)Port"] as? String ?? ""),
                  (1...65_535).contains(port) else { return nil }
            return Endpoint(host: host, port: port)
        }
        self.init(https: endpoint("HTTPS"), http: endpoint("HTTP"), socks: endpoint("SOCKS"),
                  exceptions: (dictionary["ExceptionsList"] as? [String]) ?? [])
    }

    private static func flag(_ value: Any?) -> Bool {
        if let n = value as? NSNumber { return n.intValue != 0 }
        if let s = value as? String { return s == "1" }
        return false
    }

    /// The proxy macOS has set right now (all empty when none is on).
    public static func current() -> SystemProxy {
        guard let raw = SCDynamicStoreCopyProxies(nil) as? [String: Any] else { return SystemProxy() }
        return SystemProxy(dictionary: raw)
    }

    public var isEmpty: Bool { https == nil && http == nil && socks == nil }

    private static func url(_ endpoint: Endpoint, scheme: String) -> String {
        // An IPv6 address needs brackets in a URL.
        let host = endpoint.host.contains(":") && !endpoint.host.hasPrefix("[") ? "[\(endpoint.host)]" : endpoint.host
        return "\(scheme)://\(host):\(endpoint.port)"
    }

    /// The `NO_PROXY` value for the exceptions list: macOS wildcards become the leading-dot form programs
    /// understand, and local addresses are always included.
    var noProxyValue: String {
        var out = ["localhost", "127.0.0.1", "::1"]
        for raw in exceptions {
            var item = raw.trimmingCharacters(in: .whitespaces)
            if item.isEmpty || item == "<local>" { continue }
            if item.hasPrefix("*.") { item.removeFirst() } // "*.local" → ".local"
            else if item.hasPrefix("*") { item.removeFirst() }
            if !out.contains(item) { out.append(item) }
        }
        return out.joined(separator: ",")
    }

    /// The variables to add to a child's environment. A variable the environment already sets (in either case) is
    /// never replaced: the user's own setting wins.
    /// HTTPS_PROXY / HTTP_PROXY come from the HTTPS and HTTP proxies (each falls back to the other, then to SOCKS);
    /// ALL_PROXY from SOCKS (else the web proxy); NO_PROXY from the exceptions list. Upper- and lower-case both.
    public func environment(existing: [String: String]) -> [String: String] {
        guard !isEmpty else { return [:] }
        func isSet(_ name: String) -> Bool {
            [name, name.lowercased()].contains { !(existing[$0] ?? "").isEmpty }
        }
        let web = https ?? http
        let httpsValue = (https ?? http).map { Self.url($0, scheme: "http") } ?? socks.map { Self.url($0, scheme: "socks5") }
        let httpValue = (http ?? https).map { Self.url($0, scheme: "http") } ?? socks.map { Self.url($0, scheme: "socks5") }
        let allValue = socks.map { Self.url($0, scheme: "socks5") } ?? web.map { Self.url($0, scheme: "http") }
        var out: [String: String] = [:]
        for (name, value) in [("HTTPS_PROXY", httpsValue), ("HTTP_PROXY", httpValue), ("ALL_PROXY", allValue)] {
            guard let value, !isSet(name) else { continue }
            out[name] = value
            out[name.lowercased()] = value
        }
        if !out.isEmpty, !isSet("NO_PROXY") {
            out["NO_PROXY"] = noProxyValue
            out["no_proxy"] = noProxyValue
        }
        return out
    }
}
