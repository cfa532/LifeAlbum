// Command lifedrive-gateway carries TLS for household nodes that cannot.
//
// LifeDrive's client is one published page served from a single origin. It signs
// in with a WebCrypto Ed25519 device key, which browsers only allow on a secure
// origin, and Leither advertises nodes as bare host:port -- which a browser then
// refuses to load from an HTTPS page as mixed content. So the client can resolve
// its household node correctly and still not be allowed to talk to it.
//
// This gateway is the one thing standing in that gap. A request names its node
// in the path:
//
//	/n/<nodeid>/webapi/       ->  http://<node address>/webapi/
//	/n/<nodeid>/ws/           ->  ws://<node address>/ws/
//	/n/<nodeid>/mm/<mid>:...  ->  http://<node address>/mm/<mid>:...
//	/n/<nodeid>/tus/<port>/lifedrive/download/<ticket> -> the node's download relay
//
// It holds no household state and needs no configuration per household: the node
// id is in the request and the address comes from Leither. Adding a household
// touches nothing here. That is the whole point of it -- it replaces one nginx
// vhost and one DNS record per household.
//
// See docs/LIFEDRIVE_NODE_ID_GATEWAY.md.
package main

import (
	"encoding/json"
	"errors"
	"log"
	"net"
	"net/http"
	"net/http/httputil"
	"net/url"
	"os"
	"regexp"
	"strings"
	"sync"
	"time"
)

// resolveTTL is short because a household on a dynamic address moves without
// telling anyone. It is not zero because a lookup per request would make every
// RPC pay for a DHT round trip.
const (
	resolveTTL  = 60 * time.Second
	dialTimeout = 5 * time.Second
)

type resolved struct {
	address string
	at      time.Time
}

type gateway struct {
	// leither is the node this gateway asks to resolve node ids. It answers a
	// plain HTTP GET; no hprose client is involved.
	leither string
	appID   string

	mu    sync.Mutex
	cache map[string]resolved
	// client is separate from the proxy transport so a slow resolve cannot hold
	// a proxied upload open.
	client *http.Client
	// transport is shared by every proxied request. It must be: a Transport owns
	// a connection pool, and building one per request leaks every connection it
	// opens. That exhausted the host's file descriptors -- the machine stayed up
	// and stopped accepting connections, sshd included.
	transport *http.Transport
}

// resolve turns a node id into an address to dial.
//
// It asks the LifeDrive node_ips entry, which wraps lapi.GetVar("", "ips", id).
// Private addresses are dropped: the list a node publishes includes its LAN and
// VPN addresses, and this gateway does not sit on that household's network.
func (g *gateway) resolve(nodeID string, ignoreCache bool) (string, error) {
	g.mu.Lock()
	if hit, ok := g.cache[nodeID]; ok && !ignoreCache && time.Since(hit.at) < resolveTTL {
		g.mu.Unlock()
		return hit.address, nil
	}
	g.mu.Unlock()

	endpoint := g.leither + "/entry?aid=" + url.QueryEscape(g.appID) +
		"&ver=last&entry=node_ips&node_id=" + url.QueryEscape(nodeID)
	response, err := g.client.Get(endpoint)
	if err != nil {
		return "", err
	}
	defer response.Body.Close()

	var payload struct {
		Success bool `json:"success"`
		Data    struct {
			Addresses []string `json:"addresses"`
		} `json:"data"`
	}
	if err := json.NewDecoder(response.Body).Decode(&payload); err != nil {
		return "", err
	}
	if !payload.Success {
		return "", errNotResolved
	}
	address := reachable(payload.Data.Addresses)
	if address == "" {
		return "", errNotResolved
	}

	g.mu.Lock()
	g.cache[nodeID] = resolved{address: address, at: time.Now()}
	g.mu.Unlock()
	return address, nil
}

type gatewayError string

func (e gatewayError) Error() string { return string(e) }

const errNotResolved = gatewayError("no reachable address for that node")

var (
	nodeIDPattern = regexp.MustCompile(`^[A-Za-z0-9_-]{27}$`)
	downloadRoute = regexp.MustCompile(`^/tus/(8010|3000)(/lifedrive/download/[A-Za-z0-9_-]{43})$`)
	webAssetRoute = regexp.MustCompile(`^/web/[a-f0-9]{16}(/mm/[A-Za-z0-9_-]{27}:(?:last|[0-9]+)/(?:assets/)?[A-Za-z0-9_.-]+\.(?:js|wasm))$`)
)

// sharedAddressSpace is RFC 6598 carrier-grade NAT, 100.64.0.0/10. Tailscale
// hands out addresses from it, and a node publishes its Tailscale address
// alongside its real one. net.IP.IsPrivate covers only RFC 1918, so without this
// the range looks routable and the gateway may dial an address it cannot reach.
var sharedAddressSpace = net.IPNet{IP: net.IPv4(100, 64, 0, 0), Mask: net.CIDRMask(10, 32)}

// vpnAddressSpace is 26.26.26.0/24. TweetWeb's netaddr.go filters it for the
// same reason: it belongs to a VPN range that turns up in announcements and is
// not routable from outside it.
var vpnAddressSpace = net.IPNet{IP: net.IPv4(26, 26, 26, 0), Mask: net.CIDRMask(24, 32)}

func plausiblyPublic(address string) bool {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return false
	}
	ip := net.ParseIP(strings.Trim(host, "[]"))
	if ip == nil || ip.IsLoopback() || ip.IsPrivate() || ip.IsLinkLocalUnicast() ||
		ip.IsUnspecified() || sharedAddressSpace.Contains(ip) || vpnAddressSpace.Contains(ip) {
		return false
	}
	return true
}

// reachable picks an address by connecting to all of them at once and keeping
// whichever answers first.
//
// Filtering by range cannot answer this. A node publishes every address it has
// -- LAN, VPN, carrier NAT, public -- in an order that varies between lookups,
// and which of them this gateway can reach depends on where the gateway sits,
// not on what the address looks like.
//
// Dialling them in turn was the first fix and was too slow: a node announcing
// seven addresses could spend half a minute on dead ones before trying the live
// one. Dialling concurrently and taking the first success is what TweetWeb does
// client-side, and its comment names the reason to prefer "first fulfilled" over
// "first settled" -- a fast rejection from a dead address must not cancel a
// slower healthy one.
//
// Racing also retires the IPv4-before-IPv6 preference that ordering needed. A
// gateway with no IPv6 route simply loses those dials, so the winner is chosen
// by what actually connects rather than by a guess about address family.
func reachable(addresses []string) string {
	candidates := make([]string, 0, len(addresses))
	for _, address := range addresses {
		if plausiblyPublic(address) {
			candidates = append(candidates, address)
		}
	}
	if len(candidates) == 0 {
		return ""
	}
	winners := make(chan string, len(candidates))
	var pending sync.WaitGroup
	for _, address := range candidates {
		pending.Add(1)
		go func(address string) {
			defer pending.Done()
			connection, err := net.DialTimeout("tcp", address, dialTimeout)
			if err != nil {
				return
			}
			connection.Close()
			winners <- address
		}(address)
	}
	go func() {
		pending.Wait()
		close(winners)
	}()
	// Ranging drains the channel: an empty one means every dial failed, and the
	// close above is what ends the range rather than a timeout of its own.
	for address := range winners {
		return address
	}
	log.Printf("no reachable address among %v", candidates)
	return ""
}

// splitNodePath pulls the node id out of /n/<nodeid>/<rest>.
func splitNodePath(path string) (string, string, bool) {
	if !strings.HasPrefix(path, "/n/") {
		return "", "", false
	}
	remainder := path[len("/n/"):]
	slash := strings.IndexByte(remainder, '/')
	if slash <= 0 {
		return remainder, "/", remainder != ""
	}
	return remainder[:slash], remainder[slash:], true
}

func (g *gateway) ServeHTTP(w http.ResponseWriter, r *http.Request) {
	if r.URL.Path == "/healthz" {
		w.Write([]byte("ok"))
		return
	}
	nodeID, rest, ok := splitNodePath(r.URL.Path)
	if !ok {
		http.Error(w, "address a node as /n/<nodeid>/...", http.StatusNotFound)
		return
	}
	var downloadPort string
	if strings.HasPrefix(rest, "/web/") {
		asset := webAssetRoute.FindStringSubmatch(rest)
		if asset == nil || !strings.HasPrefix(asset[1], "/mm/"+g.appID+":") {
			http.NotFound(w, r)
			return
		}
		rest = asset[1]
	}
	if rest == "/tus" || strings.HasPrefix(rest, "/tus/") {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("Referrer-Policy", "no-referrer")
		route := downloadRoute.FindStringSubmatch(rest)
		if route == nil || !nodeIDPattern.MatchString(nodeID) || r.URL.RawQuery != "" {
			http.NotFound(w, r)
			return
		}
		if r.Method != http.MethodGet && r.Method != http.MethodHead {
			w.Header().Set("Allow", "GET, HEAD")
			http.Error(w, "Method not allowed", http.StatusMethodNotAllowed)
			return
		}
		downloadPort, rest = route[1], route[2]
	}
	// Preflight is answered here and never forwarded. Leither answers OPTIONS
	// with Access-Control-Allow-Origin: * , and a browser rejects a wildcard
	// origin for a credentialed request -- which every LifeDrive call is, because
	// hprose sets withCredentials unconditionally. A credentialed preflight has
	// to echo the origin and allow credentials explicitly.
	//
	// Only preflight. Every other response carries the node's own CORS headers
	// and the gateway adds none: two Access-Control-Allow-Origin values are
	// rejected exactly like none, which is what happened when it set them here.
	if r.Method == http.MethodOptions {
		if origin := r.Header.Get("Origin"); origin != "" {
			header := w.Header()
			header.Set("Access-Control-Allow-Origin", origin)
			header.Set("Access-Control-Allow-Credentials", "true")
			header.Set("Access-Control-Allow-Methods", "GET, POST, PUT, DELETE, OPTIONS")
			requested := r.Header.Get("Access-Control-Request-Headers")
			if requested == "" {
				requested = "content-type"
			}
			header.Set("Access-Control-Allow-Headers", requested)
			header.Set("Access-Control-Max-Age", "86400")
			header.Set("Vary", "Origin")
		}
		w.WriteHeader(http.StatusNoContent)
		return
	}
	address, err := g.resolve(nodeID, false)
	if err != nil {
		log.Printf("resolve %s: %v", nodeID, err)
		http.Error(w, "that node could not be reached", http.StatusBadGateway)
		return
	}
	if downloadPort != "" {
		host, _, err := net.SplitHostPort(address)
		if err != nil {
			http.Error(w, "that node could not be reached", http.StatusBadGateway)
			return
		}
		address = net.JoinHostPort(host, downloadPort)
	}

	target := &url.URL{Scheme: "http", Host: address}
	proxy := &httputil.ReverseProxy{
		// Rewrite rather than Director: it sets X-Forwarded-* consistently and
		// leaves the outbound Host to us.
		Rewrite: func(pr *httputil.ProxyRequest) {
			pr.SetURL(target)
			pr.Out.URL.Path = rest
			pr.Out.URL.RawQuery = r.URL.RawQuery
			pr.Out.Host = address
			pr.SetXForwarded()
		},
		// A cached address that has moved looks exactly like a dead node. Drop
		// the entry so the next request re-resolves instead of failing until the
		// TTL expires.
		ErrorHandler: func(w http.ResponseWriter, _ *http.Request, err error) {
			if downloadPort != "" {
				log.Printf("download relay for %s at %s unavailable", nodeID, address)
			} else {
				log.Printf("proxy %s -> %s: %v", nodeID, address, err)
			}
			g.mu.Lock()
			delete(g.cache, nodeID)
			g.mu.Unlock()
			http.Error(w, "that node could not be reached", http.StatusBadGateway)
		},
		// No response timeout: uploads and long polls run through here.
		Transport: g.transport,
	}
	if downloadPort != "" {
		proxy.ModifyResponse = func(response *http.Response) error {
			if response.StatusCode >= 300 && response.StatusCode < 400 {
				return errors.New("unexpected download relay redirect")
			}
			response.Header.Del("Cache-Control") // The gateway sets no-store on every outcome.
			response.Header.Del("Referrer-Policy")
			response.Header.Set("X-Accel-Buffering", "no")
			return nil
		}
	}
	proxy.ServeHTTP(w, r)
}

func env(name, fallback string) string {
	if value := strings.TrimSpace(os.Getenv(name)); value != "" {
		return value
	}
	return fallback
}

func main() {
	g := &gateway{
		leither: env("LIFEDRIVE_GATEWAY_LEITHER", "http://127.0.0.1:4801"),
		appID:   env("LIFEDRIVE_GATEWAY_APP_ID", "FKI2uZtAp6ZjUeecxQ4PvBq4bvK"),
		cache:   map[string]resolved{},
		client:  &http.Client{Timeout: 15 * time.Second},
		transport: &http.Transport{
			DialContext:         (&net.Dialer{Timeout: 10 * time.Second}).DialContext,
			TLSHandshakeTimeout: 10 * time.Second,
			MaxIdleConns:        100,
			MaxIdleConnsPerHost: 8,
			IdleConnTimeout:     90 * time.Second,
		},
	}
	listen := env("LIFEDRIVE_GATEWAY_LISTEN", "127.0.0.1:4810")
	log.Printf("lifedrive-gateway on %s, resolving through %s", listen, g.leither)
	server := &http.Server{Addr: listen, Handler: g, ReadHeaderTimeout: 15 * time.Second}
	log.Fatal(server.ListenAndServe())
}
