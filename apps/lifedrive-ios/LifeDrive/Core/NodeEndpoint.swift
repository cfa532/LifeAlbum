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
        // Leither advertises every address the node is bound to. Which of them
        // work depends on where the phone is, so they are all raced and the
        // answer is checked -- see firstResponding. Loopback and link-local are
        // dropped here because they can only ever mean this phone.
        return list.compactMap { $0.stringValue }
            .filter { !$0.hasPrefix("127.") && !$0.hasPrefix("169.254.") && !$0.hasPrefix("[::1]") }
            .compactMap { URL(string: "http://\($0)") }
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
        guard !candidates.isEmpty else { return nil }
        return await withTaskGroup(of: URL?.self) { group in
            let expected = nodeID
            for candidate in candidates {
                group.addTask {
                    let client = HproseClient(endpoint: candidate, timeout: 4)
                    guard let health = try? await client.runMApp("health", request: [:]),
                          health["status"]?.stringValue == "ok",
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
