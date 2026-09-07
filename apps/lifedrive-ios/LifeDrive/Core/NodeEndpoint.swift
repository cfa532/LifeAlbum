import Foundation

/// Where this household's node is, from a phone.
///
/// A phone is not a browser, so none of what shapes the web client applies here:
/// there is no mixed-content rule, no secure-origin requirement, and no reason
/// for a household's bytes to leave the house. The direct address is therefore
/// the goal and the gateway is the fallback, which is the reverse of the web
/// client's order.
///
/// The node id comes from the identity file. Addresses come from Leither, via
/// the `node_ips` entry, and they go stale -- a home connection's address can
/// change mid-session -- so a resolved endpoint is cached but never trusted
/// past a failure.
actor NodeEndpoint {
    static let gatewayHost = "https://gw.inoku.uk"

    private let nodeID: String
    private var resolved: URL?

    init(nodeID: String) {
        self.nodeID = nodeID
        if let cached = UserDefaults.standard.url(forKey: Self.cacheKey(nodeID)) {
            resolved = cached
        }
    }

    private static func cacheKey(_ nodeID: String) -> String { "lifedrive.node-endpoint.\(nodeID)" }

    static func gatewayURL(for nodeID: String) -> URL? {
        guard nodeID.count == 27 else { return nil }
        return URL(string: "\(gatewayHost)/n/\(nodeID)")
    }

    /// The address to use for the next call. Resolution runs once; afterwards
    /// this is the cached answer until `retire()` says it stopped working.
    func current() async -> URL? {
        if let resolved { return resolved }
        let endpoint = await resolve()
        resolved = endpoint
        if let endpoint { UserDefaults.standard.set(endpoint, forKey: Self.cacheKey(nodeID)) }
        return endpoint
    }

    /// Called when a request through the current endpoint failed at the
    /// transport. The address is dropped rather than repaired: the next call
    /// resolves again, which is the only thing that recovers a node whose
    /// address changed.
    func retire() {
        resolved = nil
        UserDefaults.standard.removeObject(forKey: Self.cacheKey(nodeID))
    }

    private func resolve() async -> URL? {
        guard let gateway = Self.gatewayURL(for: nodeID) else { return nil }
        // Ask through the gateway, because at this moment nothing else is known
        // to reach the node at all.
        let addresses = await nodeAddresses(through: gateway)
        if let direct = await firstResponding(addresses) { return direct }
        return gateway
    }

    private func nodeAddresses(through gateway: URL) async -> [URL] {
        // Kept short. If the gateway is slow the gateway itself is still a
        // usable answer, and waiting 45 seconds for a better one is not.
        let client = HproseClient(endpoint: gateway, timeout: 10)
        guard let data = try? await client.runMApp("node_ips", request: ["node_id": nodeID]),
              let list = data["addresses"]?.listValue else { return [] }
        return Self.routable(list.compactMap { $0.stringValue })
    }

    /// The advertised addresses a phone could actually use, best first.
    ///
    /// A node advertises every address it is bound to, and most of them are
    /// noise to a phone:
    ///
    /// - **loopback and link-local** can only ever mean this phone;
    /// - **carrier-grade NAT, 100.64/10**, is the range Tailscale and similar
    ///   hand out. It is reachable only from inside that overlay, and a phone
    ///   that is not on it pays a full timeout to learn so.
    ///
    /// What is left is ordered household-first. On the home network the LAN
    /// address wins immediately and the household's bytes never leave the
    /// house; elsewhere it fails and the public address answers. The reverse
    /// order would work too, but at home a router that hairpins its own public
    /// address would send every byte out to the internet and back.
    ///
    /// Other VPN ranges are deliberately not filtered: a private literal on a
    /// VPN is indistinguishable from a home LAN by its address alone, and if
    /// the phone is on that VPN it is a good route. It costs one slot in a race
    /// and is rejected by the identity check if it is the wrong machine.
    static func routable(_ advertised: [String]) -> [URL] {
        var lan: [URL] = []
        var wide: [URL] = []
        for address in advertised {
            let trimmed = address.trimmingCharacters(in: .whitespaces)
            guard !trimmed.isEmpty, let url = URL(string: "http://\(trimmed)") else { continue }
            let host = url.host ?? ""
            if host.isEmpty || host == "::1" || host.hasPrefix("127.") || host.hasPrefix("169.254.") { continue }
            if isCarrierGradeNAT(host) { continue }
            if isPrivate(host) { lan.append(url) } else { wide.append(url) }
        }
        return lan + wide
    }

    private static func isPrivate(_ host: String) -> Bool {
        if host.hasPrefix("192.168.") || host.hasPrefix("10.") { return true }
        guard host.hasPrefix("172.") else { return false }
        let parts = host.split(separator: ".")
        guard parts.count > 1, let second = Int(parts[1]) else { return false }
        return (16...31).contains(second)
    }

    /// 100.64.0.0/10.
    private static func isCarrierGradeNAT(_ host: String) -> Bool {
        let parts = host.split(separator: ".")
        guard parts.count == 4, parts[0] == "100", let second = Int(parts[1]) else { return false }
        return (64...127).contains(second)
    }

    /// Races the candidates and takes the first that answers *as this node*.
    ///
    /// Racing rather than trying each in turn matters because an unreachable
    /// address costs a full connect timeout and a node advertises several. Off
    /// the household's network its LAN addresses simply lose the race; on it
    /// they win, which is what keeps a household's bytes off the internet.
    ///
    /// The identity check is the part that cannot be skipped. A private address
    /// is not unique -- 192.168.1.5 exists on every network -- so elsewhere it
    /// may not merely fail but answer, from a different machine. health reports
    /// the node id, so the wrong machine is rejected rather than adopted.
    /// Tweet-iOS drops private literals outright for this reason; checking the
    /// identity keeps the direct LAN route at home without the hazard.
    private func firstResponding(_ candidates: [URL]) async -> URL? {
        // Two at a time, which is what Tweet-iOS probes providers with and for
        // the reason it gives there: it avoids stampeding weak nodes. Its other
        // path uses four, but that one is aimed at large well-connected access
        // nodes -- a household drive is a small machine on a home connection,
        // and four simultaneous health probes is a burst it has no reason to
        // absorb. Two is still enough that a dead address cannot hold up the
        // next pair.
        let batchSize = 2
        for start in stride(from: 0, to: candidates.count, by: batchSize) {
            let batch = Array(candidates[start..<min(start + batchSize, candidates.count)])
            if let winner = await raceBatch(batch) { return winner }
        }
        return nil
    }

    private func raceBatch(_ batch: [URL]) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            let expected = nodeID
            for candidate in batch {
                group.addTask {
                    let client = HproseClient(endpoint: candidate, timeout: 4)
                    guard let health = try? await client.runMApp("health", request: [:]),
                          health["status"]?.stringValue == "ok",
                          // The identity check that cannot be skipped: a private
                          // address is not unique -- 192.168.1.5 exists on every
                          // network -- so elsewhere it may not merely fail but
                          // answer, from a different machine.
                          health["node_id"]?.stringValue == expected else { return nil }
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
