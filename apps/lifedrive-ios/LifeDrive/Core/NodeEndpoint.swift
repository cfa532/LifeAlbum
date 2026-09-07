import Foundation

/// Where this household's node is, from a phone.
///
/// A phone is not a browser: no mixed-content rule, no secure-origin
/// requirement, and no reason for a household's bytes to leave the house. So a
/// direct address is the goal and the gateway is the fallback -- the reverse of
/// the web client's order.
actor NodeEndpoint {
    static let gatewayHost = "https://gw.inoku.uk"

    private let nodeID: String
    private var resolved: URL?
    /// True while the answer is the gateway. It is a way through, not the node's
    /// address, so it is never treated as settled.
    private var onFallback = false
    private var lastDirectAttempt = Date.distantPast
    /// How often to go looking for a direct route while on the gateway.
    private let directRetry: TimeInterval = 20

    init(nodeID: String) {
        self.nodeID = nodeID
        // Stored as a string, not with url(forKey:). That accessor turns a
        // plain string value into a file URL -- file:///https:/... -- which
        // fails silently and forever.
        let cached = UserDefaults.standard.string(forKey: Self.cacheKey(nodeID)).flatMap(URL.init(string:))
        resolved = cached
        // An older build cached the gateway as though it were an answer. Nothing
        // would ever have dislodged it: the gateway serves RPC perfectly well,
        // so no call fails, so nothing re-resolves -- and video stays broken
        // because the gateway drops Range.
        onFallback = cached?.absoluteString.hasPrefix(Self.gatewayHost) ?? false
    }

    private static func cacheKey(_ nodeID: String) -> String { "lifedrive.node-endpoint.\(nodeID)" }

    static func gatewayURL(for nodeID: String) -> URL? {
        guard nodeID.count == 27 else { return nil }
        return URL(string: "\(gatewayHost)/n/\(nodeID)")
    }

    func current() async -> URL? {
        if let resolved, !onFallback { return resolved }
        // On the gateway, keep looking for the node itself. Throttled, because
        // this runs before calls rather than in the background.
        if onFallback, Date().timeIntervalSince(lastDirectAttempt) < directRetry { return resolved }
        lastDirectAttempt = Date()
        guard let endpoint = await resolve() else { return resolved }
        resolved = endpoint
        // Only a direct address is remembered. Persisting the gateway is what
        // pinned a phone to it across launches.
        if onFallback {
            UserDefaults.standard.removeObject(forKey: Self.cacheKey(nodeID))
        } else {
            UserDefaults.standard.set(endpoint.absoluteString, forKey: Self.cacheKey(nodeID))
        }
        return endpoint
    }

    /// Drops the address after a transport failure, so the next call resolves
    /// again. A home connection's address moves; this is what recovers from it.
    func retire() {
        resolved = nil
        onFallback = false
        lastDirectAttempt = .distantPast
        UserDefaults.standard.removeObject(forKey: Self.cacheKey(nodeID))
    }

    private func resolve() async -> URL? {
        guard let gateway = Self.gatewayURL(for: nodeID) else { return nil }
        // The gateway is both how the addresses are looked up and the way
        // through when none of them answers -- but it cannot serve video, since
        // it drops Range headers, so reaching the node directly is the goal.
        if let direct = await firstResponding(await nodeAddresses(through: gateway)) {
            onFallback = false
            return direct
        }
        onFallback = true
        return gateway
    }

    private func nodeAddresses(through gateway: URL) async -> [URL] {
        // Short: a slow gateway is no reason to wait when the gateway is itself
        // the fallback.
        let client = HproseClient(endpoint: gateway, timeout: 10)
        guard let data = try? await client.runMApp("node_ips", request: ["node_id": nodeID]),
              let list = data["addresses"]?.listValue else { return [] }
        return Self.routable(list.compactMap { $0.stringValue })
    }

    /// Usable addresses, household first.
    ///
    /// A node advertises everything it is bound to. Loopback and link-local can
    /// only mean this phone, and 100.64/10 is the overlay range Tailscale hands
    /// out -- reachable only from inside it, a full timeout to discover
    /// otherwise. Other private addresses stay: reaching the node across the
    /// house is a first-class way to use LifeDrive, and LAN first means a router
    /// that hairpins its own public address cannot send local traffic out and
    /// back.
    static func routable(_ advertised: [String]) -> [URL] {
        var lan: [URL] = [], wide: [URL] = []
        for address in advertised {
            guard let url = URL(string: "http://\(address.trimmingCharacters(in: .whitespaces))"),
                  let host = url.host, !host.isEmpty else { continue }
            switch kind(of: host) {
            case .unusable: continue
            case .local: lan.append(url)
            case .wide: wide.append(url)
            }
        }
        return lan + wide
    }

    private enum Reach { case unusable, local, wide }

    private static func kind(of host: String) -> Reach {
        if host == "::1" || host.hasPrefix("127.") || host.hasPrefix("169.254.") { return .unusable }
        let octets = host.split(separator: ".").compactMap { Int($0) }
        if octets.count == 4 {
            if octets[0] == 100 && (64...127).contains(octets[1]) { return .unusable }  // 100.64/10
            if octets[0] == 10 || (octets[0] == 192 && octets[1] == 168) { return .local }
            if octets[0] == 172 && (16...31).contains(octets[1]) { return .local }
        }
        return .wide
    }

    /// The first address that answers *as this node*.
    ///
    /// The identity check is not optional: 192.168.1.5 exists on every network,
    /// so away from home it may not fail but answer, from a different machine.
    ///
    /// Two at a time, as Tweet-iOS probes providers, to avoid stampeding a small
    /// node -- its other path uses four, but that one aims at large access nodes.
    private func firstResponding(_ candidates: [URL]) async -> URL? {
        for pair in stride(from: 0, to: candidates.count, by: 2).map({
            Array(candidates[$0..<min($0 + 2, candidates.count)])
        }) {
            if let winner = await race(pair) { return winner }
        }
        return nil
    }

    private func race(_ pair: [URL]) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            let expected = nodeID
            for candidate in pair {
                group.addTask {
                    let health = try? await HproseClient(endpoint: candidate, timeout: 4)
                        .runMApp("health", request: [:])
                    guard health?["status"]?.stringValue == "ok",
                          health?["node_id"]?.stringValue == expected else { return nil }
                    return candidate
                }
            }
            for await winner in group where winner != nil {
                group.cancelAll()
                return winner
            }
            return nil
        }
    }
}
