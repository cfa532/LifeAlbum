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
        let advertised = await nodeAddresses(through: gateway)
        if let direct = await firstResponding(advertised) {
            onFallback = false
            return direct
        }
        // The gateway is one machine, and until now the only way a phone could
        // find its node at all: with it down, a phone whose remembered address
        // had also gone was simply lost. Any node running LifeDrive can answer
        // node_ips, because that entry is a DHT lookup rather than a registry
        // of the gateway's own.
        //
        // Only when the gateway said nothing. An answer that no address
        // responded to is not a reason to ask again elsewhere: both read the
        // same DHT record, so a second source returns the same list, and this
        // runs every time the fallback re-checks for a direct route.
        if advertised.isEmpty, let direct = await firstResponding(await bootstrapAddresses()) {
            onFallback = false
            return direct
        }
        onFallback = true
        return gateway
    }

    // MARK: - Finding the node without the gateway

    /// The entry pages to ask, in order.
    ///
    /// A page is a domain bound to the published application with `mimei
    /// setdomain` on some node; the page it serves names the application and
    /// every node currently running it. Binding the same application on several
    /// nodes is what makes this list a list -- one name per node, so no single
    /// one of them is the way in. Overridable, so a household can add its own
    /// without a new build.
    static var bootstrapPages: [String] {
        let stored = UserDefaults.standard.string(forKey: "lifedrive.bootstrap-pages") ?? ""
        let custom = stored.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return custom.isEmpty ? Self.publishedEntryPages : custom
    }

    /// The names bound to the LifeDrive application with `mimei setdomain`.
    ///
    /// Not drive.inoku.uk: that host is nginx serving the built client from
    /// disk and is deliberately not a Leither node, so it carries no setParam
    /// block and `setdomain` refuses it for having no host id.
    ///
    /// Plain HTTP throughout, deliberately. A name has to be able to resolve
    /// straight to its own machine -- one that terminates on AV1 like every
    /// other one cannot be the way in when AV1 is what is missing -- and a node
    /// reached that way holds no certificate. Nothing is read from these pages
    /// but the application id and the addresses its nodes publish, both of
    /// which the DHT hands to anyone who asks, and the node_ips calls that
    /// follow are plain HTTP to those same nodes.
    private static let publishedEntryPages = [
        "http://lifedrive.inoku.uk",
        "http://minipc.inoku.uk",
    ]

    /// This node's addresses, learned from a node that is not the gateway.
    private func bootstrapAddresses() async -> [URL] {
        for page in Self.bootstrapPages {
            guard let url = URL(string: page.contains("://") ? page : "https://\(page)"),
                  let html = await Self.fetchPage(url) else { continue }
            let entry = Self.entryParameters(in: html)
            guard let advertised = entry.addresses else { continue }
            for host in Self.entryCandidates(in: advertised) {
                // Short: this is already the slow path, and the next candidate
                // is a different machine.
                let client = HproseClient(endpoint: host, timeout: 8)
                guard let data = try? await client.runMApp("node_ips", request: ["node_id": nodeID],
                                                           appID: entry.applicationID ?? LifeDrive.appID),
                      let list = data["addresses"]?.listValue else { continue }
                let usable = Self.routable(list.compactMap { $0.stringValue })
                if !usable.isEmpty { return usable }
            }
        }
        return []
    }

    private static func fetchPage(_ url: URL) async -> String? {
        var request = URLRequest(url: url)
        request.timeoutInterval = 8
        guard let (data, _) = try? await URLSession.shared.data(for: request) else { return nil }
        return String(data: data, encoding: .utf8)
    }

    /// What a Leither-bound domain says about the application it serves.
    ///
    /// The page carries a `window.setParam({...})` call whose `addrs` groups
    /// every address by node, and whose `mid` is the application. Read rather
    /// than executed, so this is string work, not a JavaScript engine.
    static func entryParameters(in html: String) -> (applicationID: String?, addresses: String?) {
        guard let call = html.range(of: "setParam(") else { return (nil, nil) }
        let body = html[call.upperBound...]

        var applicationID: String?
        if let named = body.range(of: "mid:"),
           let opening = body[named.upperBound...].firstIndex(of: "\""),
           let closing = body[body.index(after: opening)...].firstIndex(of: "\"") {
            applicationID = String(body[body.index(after: opening)..<closing])
        }

        var addresses: String?
        if let named = body.range(of: "addrs:"),
           let opening = body[named.upperBound...].firstIndex(of: "["),
           let closing = Self.matchingBracket(in: body, from: opening) {
            addresses = String(body[opening...closing])
        }
        return (applicationID, addresses)
    }

    /// The index closing the bracket at `opening`.
    ///
    /// Quoted spans are skipped rather than counted: an IPv6 address is written
    /// "[2001:db8::1]:8080", and its brackets would otherwise read as nesting.
    private static func matchingBracket(in text: Substring, from opening: Substring.Index) -> Substring.Index? {
        var depth = 0
        var inQuotes = false
        var index = opening
        while index < text.endIndex {
            let character = text[index]
            if character == "\"" {
                inQuotes.toggle()
            } else if !inQuotes {
                if character == "[" { depth += 1 }
                else if character == "]" {
                    depth -= 1
                    if depth == 0 { return index }
                }
            }
            index = text.index(after: index)
        }
        return nil
    }

    /// Nodes to ask, ordered so consecutive candidates are different machines.
    ///
    /// `addrs` groups addresses by node -- one node appears several times
    /// because it is bound to several interfaces -- and ranks each node's
    /// addresses by how fast that interface answers. Flattening the whole thing
    /// by rank throws the grouping away and can put two addresses of one
    /// machine side by side, so a node that is down costs its timeout once per
    /// interface before a different node is tried at all. Take one address per
    /// node per round instead. Tweet-iOS orders the same data the same way.
    ///
    /// Only wide addresses survive: these are other households' nodes, so their
    /// LAN and overlay addresses cannot mean anything from here -- and a 10.x
    /// address from someone else's house is a full timeout against whatever
    /// happens to hold it on ours.
    static func entryCandidates(in advertised: String) -> [URL] {
        let groups = nodeGroups(in: advertised)
            .map { addressRanking(in: $0) }
            .filter { !$0.isEmpty }
        guard let deepest = groups.map(\.count).max() else { return [] }

        var ordered: [URL] = []
        var seen = Set<String>()
        for rank in 0..<deepest {
            let round = groups
                .compactMap { rank < $0.count ? $0[rank] : nil }
                .sorted { $0.metric < $1.metric }
            for candidate in round where seen.insert(candidate.host).inserted {
                if let url = URL(string: "http://\(candidate.host)") { ordered.append(url) }
            }
        }
        return ordered
    }

    private static func nodeGroups(in raw: String) -> [Substring] {
        var groups: [Substring] = []
        var depth = 0
        var start: String.Index?
        var inQuotes = false
        for index in raw.indices {
            let character = raw[index]
            if character == "\"" { inQuotes.toggle(); continue }
            guard !inQuotes else { continue }
            if character == "[" {
                depth += 1
                // Depth 1 is the list of nodes; depth 2 is one node's addresses.
                if depth == 2 { start = index }
            } else if character == "]" {
                if depth == 2, let opened = start {
                    groups.append(raw[opened...index])
                    start = nil
                }
                depth -= 1
            }
        }
        return groups
    }

    /// One node's usable addresses, quickest first. The metric is read as a
    /// decimal because nodes publish it both as an integer and as a fraction.
    private static func addressRanking(in group: Substring) -> [(host: String, metric: Double)] {
        let pattern = #""([^"]+)"\s*,\s*(\d+(?:\.\d+)?)"#
        guard let expression = try? NSRegularExpression(pattern: pattern) else { return [] }
        let text = String(group)
        let whole = NSRange(text.startIndex..<text.endIndex, in: text)
        var ranked: [(host: String, metric: Double)] = []
        for match in expression.matches(in: text, range: whole) {
            guard let hostRange = Range(match.range(at: 1), in: text),
                  let metricRange = Range(match.range(at: 2), in: text),
                  let metric = Double(text[metricRange]) else { continue }
            let host = String(text[hostRange])
            guard let parsed = URL(string: "http://\(host)"), let name = parsed.host,
                  kind(of: name) == .wide else { continue }
            ranked.append((host: host, metric: metric))
        }
        return ranked.sorted { $0.metric < $1.metric }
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
