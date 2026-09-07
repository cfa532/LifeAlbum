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
        let client = HproseClient(endpoint: gateway)
        guard let data = try? await client.runMApp("node_ips", request: ["node_id": nodeID]),
              let list = data["addresses"]?.listValue else { return [] }
        // Leither advertises bare host:port. On a phone that is directly usable.
        return list.compactMap { $0.stringValue }.compactMap { URL(string: "http://\($0)") }
    }

    /// Races the candidates instead of trying them in turn, for the same reason
    /// the gateway does: an unreachable address costs a full connect timeout,
    /// and a node advertising four of them would otherwise take four timeouts
    /// to declare unreachable.
    private func firstResponding(_ candidates: [URL]) async -> URL? {
        guard !candidates.isEmpty else { return nil }
        return await withTaskGroup(of: URL?.self) { group in
            for candidate in candidates {
                group.addTask {
                    let client = HproseClient(endpoint: candidate, timeout: 4)
                    guard let health = try? await client.runMApp("health", request: [:]),
                          health["status"]?.stringValue == "ok" else { return nil }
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
