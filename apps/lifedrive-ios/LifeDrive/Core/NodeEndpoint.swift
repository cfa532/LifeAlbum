import Foundation
import Network
import os

/// Resolves the household directly through Leither entry pages. No gateway hop.
actor NodeEndpoint {
    private let nodeID: String
    private var resolved: URL?
    private var resolving: Task<URL?, Never>?
    private var resolutionID: UUID?
    private var pathMonitor: NWPathMonitor?
    private var receivedInitialPath = false
    private var pathGeneration: UInt64 = 0

    /// One per node, so every client in the app learns together that an address
    /// failed. With one each, a failure in one left the others on the dead address.
    static func of(_ nodeID: String) -> NodeEndpoint {
        known.withLock { known in
            if let endpoint = known[nodeID] { return endpoint }
            let endpoint = NodeEndpoint(nodeID: nodeID)
            known[nodeID] = endpoint
            return endpoint
        }
    }
    private static let known = OSAllocatedUnfairLock<[String: NodeEndpoint]>(initialState: [:])

    private init(nodeID: String) {
        self.nodeID = nodeID
        let cached = UserDefaults.standard.string(forKey: Self.cacheKey(nodeID)).flatMap(URL.init(string:))
        if let cached, !(cached.host?.lowercased().hasPrefix("gw.") ?? false) { resolved = cached }
    }

    private static func cacheKey(_ nodeID: String) -> String { "lifedrive.node-endpoint.\(nodeID)" }

    deinit { pathMonitor?.cancel() }

    private func monitorNetworkChanges() {
        guard pathMonitor == nil else { return }
        let monitor = NWPathMonitor()
        pathMonitor = monitor
        monitor.pathUpdateHandler = { [weak self] _ in
            Task { await self?.networkPathChanged() }
        }
        monitor.start(queue: DispatchQueue(label: "uk.inoku.lifedrive.node-path"))
    }

    private func networkPathChanged() {
        // The first callback describes the current network, not a transition.
        guard receivedInitialPath else { receivedInitialPath = true; return }
        pathGeneration &+= 1
        resolving?.cancel()
        resolving = nil
        resolutionID = nil
        retire()
    }

    func current() async -> URL? {
        guard !Task.isCancelled else { return nil }
        monitorNetworkChanges()
        let generation = pathGeneration
        // A known route is the node's until a request through it fails
        // (retire) or the network changes; discovery runs only when there is none.
        if resolving == nil && resolved == nil {
            let request = UUID()
            resolutionID = request
            resolving = Task {
                let endpoint = await firstResponding(await bootstrapAddresses())
                finishResolution(endpoint, request: request)
                return endpoint
            }
        }
        if let resolved { return resolved }
        _ = await resolving?.value
        guard !Task.isCancelled else { return nil }
        // A discovery started on the previous network must not supply a route.
        if generation != pathGeneration { return await current() }
        return resolved
    }

    private func finishResolution(_ endpoint: URL?, request: UUID) {
        guard resolutionID == request else { return }
        if let endpoint {
            resolved = endpoint
            UserDefaults.standard.set(endpoint.absoluteString, forKey: Self.cacheKey(nodeID))
        }
        resolving = nil
        resolutionID = nil
    }

    func retire(_ failed: URL? = nil) {
        // A slow failure must not erase a newer route found by another request.
        if let failed, let resolved, failed != resolved { return }
        // Let an already-running race replace the failed cached route.
        resolved = nil
        UserDefaults.standard.removeObject(forKey: Self.cacheKey(nodeID))
    }

    /// Whether `node` is still the address in use: false once a request through
    /// it has failed or the network has changed.
    func holds(_ node: URL) -> Bool { resolved == node }

    /// One try of a request at the node's address, which is given up if the
    /// connection fails, so that the next try looks the node up again.
    nonisolated func attempt<T: Sendable>(_ action: (URL) async throws -> T) async throws -> T {
        guard let node = await current() else {
            try Task.checkCancellation()
            throw HouseholdError(L("Your node could not be reached."), isConnectionFailure: true)
        }
        do { return try await action(node) }
        catch {
            if NodeConnection.connectionFailure(error) { await retire(node) }
            throw error
        }
    }

    /// Reads a file URL built earlier from this node's address. Each try goes to
    /// the address the node has now, so a retry does not repeat a dead one.
    nonisolated func read<T: Sendable>(_ remote: URL, action: @escaping @Sendable (URL) async throws -> T) async throws -> T {
        try await NodeConnection.shared.request(node: nodeID, replayable: true) {
            // Signed file URLs name no address; their requests look the node up themselves.
            guard remote.scheme == "http", var parts = URLComponents(url: remote, resolvingAgainstBaseURL: false) else {
                return try await action(remote)
            }
            return try await self.attempt { node in
                let origin = URLComponents(url: node, resolvingAgainstBaseURL: false)
                parts.scheme = origin?.scheme; parts.encodedHost = origin?.encodedHost; parts.port = origin?.port
                guard let url = parts.url else { throw URLError(.badURL) }
                return try await action(url)
            }
        }
    }

    /// The entry pages to ask, in order.
    ///
    /// A page is a domain bound to the published application with `mimei
    /// setdomain`; the page it serves carries a `window.setParam` block that
    /// names the application and every node currently running it. That is the
    /// whole of what is read from it. Overridable, so a household can add its
    /// own without a new build.
    static var bootstrapPages: [String] {
        let stored = UserDefaults.standard.string(forKey: "lifedrive.bootstrap-pages") ?? ""
        let custom = stored.split(separator: ",")
            .map { $0.trimmingCharacters(in: .whitespaces) }
            .filter { !$0.isEmpty }
        return custom.isEmpty ? Self.publishedEntryPages : custom
    }

    /// The names bound to the LifeDrive application with `mimei setdomain`.
    ///
    /// drive.lepan.org is the same name the web client is served from. It is
    /// proxied to AV1's Leither, so its page is a Leither boot page and its
    /// `setParam` lists every node, minipc and AV1 included, rather than being a
    /// static host that carries none. drive.lepan.org.cn is the same boot page
    /// served from the Shanghai mirror (ICP-filed domain), so a mainland device
    /// need not reach AV1 for first-run discovery. See
    /// docs/LIFEDRIVE_REACHING_A_NODE.md.
    ///
    /// Plain HTTP, deliberately. A node reached by address holds no certificate.
    /// Nothing is read from these pages but the application id and the addresses
    /// its nodes publish, both of which the DHT hands to anyone who asks, and the
    /// node_ips calls that follow are plain HTTP to those same nodes. A node
    /// reached once is remembered, so a later open does not need these pages.
    private static let publishedEntryPages = [
        "http://drive.lepan.org",
        "http://drive.lepan.org.cn",
    ]

    /// This node's addresses, learned from a node that is not the gateway.
    private func bootstrapAddresses() async -> [URL] {
        let expected = nodeID
        return await withTaskGroup(of: [URL].self) { pages in
            for page in Self.bootstrapPages.prefix(4) {
                pages.addTask {
                    guard !Task.isCancelled,
                          let url = URL(string: page.contains("://") ? page : "http://" + page),
                          let html = await Self.fetchPage(url),
                          let advertised = Self.entryParameters(in: html).addresses else { return [] }
                    return await withTaskGroup(of: [URL].self) { nodes in
                        for host in Self.entryCandidates(in: advertised).prefix(4) {
                            nodes.addTask {
                                guard !Task.isCancelled else { return [] }
                                let value = try? await HproseClient(endpoint: host, timeout: 4)
                                    .invoke("GetVar", [.string(""), .string("ips"), .string(expected)])
                                guard let addresses = value?.stringValue else { return [] }
                                return Self.routable(addresses.split(separator: ",").map(String.init))
                            }
                        }
                        for await result in nodes where !result.isEmpty {
                            nodes.cancelAll()
                            return result
                        }
                        return []
                    }
                }
            }
            for await result in pages where !result.isEmpty {
                pages.cancelAll()
                return result
            }
            return []
        }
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
        var seen = Set<String>()
        for address in advertised {
            guard let url = URL(string: "http://\(address.trimmingCharacters(in: .whitespaces))"),
                  let host = url.host, !host.isEmpty,
                  seen.insert(url.absoluteString).inserted else { continue }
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
    /// Give LAN a short head start, then race public addresses independently.
    /// Several stale LAN interfaces must not delay access over mobile data.
    private func firstResponding(_ candidates: [URL]) async -> URL? {
        let local = candidates.filter { Self.kind(of: $0.host ?? "") == .local }
        let wide = candidates.filter { Self.kind(of: $0.host ?? "") == .wide }
        return await withTaskGroup(of: URL?.self) { group in
            if !local.isEmpty { group.addTask { await self.firstRespondingBatch(local) } }
            if !wide.isEmpty {
                group.addTask {
                    if !local.isEmpty {
                        do { try await Task.sleep(for: .milliseconds(250)) }
                        catch { return nil }
                    }
                    return await self.firstRespondingBatch(wide)
                }
            }
            for await winner in group where winner != nil {
                group.cancelAll()
                return winner
            }
            return nil
        }
    }

    private func firstRespondingBatch(_ candidates: [URL]) async -> URL? {
        for batch in stride(from: 0, to: candidates.count, by: 4).map({
            Array(candidates[$0..<min($0 + 4, candidates.count)])
        }) {
            guard !Task.isCancelled else { return nil }
            if let winner = await race(batch) { return winner }
        }
        return nil
    }

    private func race(_ batch: [URL]) async -> URL? {
        await withTaskGroup(of: URL?.self) { group in
            let expected = nodeID
            for candidate in batch {
                group.addTask {
                    guard !Task.isCancelled else { return nil }
                    let identity = try? await HproseClient(endpoint: candidate, timeout: 4)
                        .invoke("GetVar", [.string(""), .string("hostid")])
                    guard !Task.isCancelled, identity?.stringValue == expected else { return nil }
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
