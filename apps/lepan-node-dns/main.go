// lepan-node-dns is LePan's DNS registrar (docs/LEPAN_NODE_DOMAINS.md). It runs on
// AV1, holds the only Cloudflare credential, and gives every LePan node that is
// reachable from the internet one A record, <label>.drive.lepan.org, plus the
// short-lived TXT record its Let's Encrypt certificate needs. Nodes never hold
// the credential. The sysadmin manual is docs/LEPAN_NODE_DOMAINS_ADMIN.md.
package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/base32"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"strings"
	"sync"
	"time"
)

type config struct {
	Listen    string `json:"listen"`     // loopback, behind nginx: 127.0.0.1:8095
	ZoneID    string `json:"zone_id"`    // Cloudflare zone ID of lepan.org
	TokenFile string `json:"token_file"` // root-only file holding the Cloudflare API token
	Zone      string `json:"zone"`       // drive.lepan.org
	Leither   string `json:"leither"`    // this node's Leither: http://127.0.0.1:4801
	AppID     string `json:"app_id"`     // LifeDrive application ID
	MaxNodes  int    `json:"max_nodes"`  // node records allowed in the zone (180)
	StateFile string `json:"state_file"` // node records, written atomically
}

type nodeRecord struct {
	Name     string    `json:"name"`
	Address  string    `json:"address"`
	RecordID string    `json:"record_id"`
	Seen     time.Time `json:"seen"`
	Issued   []int64   `json:"issued,omitempty"` // unix times of acme requests in the last day
}

type challenge struct {
	recordIDs []string
	expires   time.Time
}

type registrar struct {
	cfg        config
	token      string
	mu         sync.Mutex
	nodes      map[string]*nodeRecord // by node ID; persisted
	lastSeen   map[string]time.Time   // register rate limit
	challenges map[string]*challenge  // by node ID
	client     *http.Client
}

const (
	registerEvery  = time.Minute
	acmePerDay     = 6
	challengeLife  = 10 * time.Minute
	recordLifetime = 30 * 24 * time.Hour
)

func main() {
	path := flag.String("config", "/etc/lepan-node-dns/config.json", "configuration file")
	flag.Parse()
	data, err := os.ReadFile(*path)
	if err != nil {
		log.Fatal(err)
	}
	var cfg config
	if err := json.Unmarshal(data, &cfg); err != nil {
		log.Fatal(err)
	}
	if cfg.Listen == "" || cfg.ZoneID == "" || cfg.TokenFile == "" || cfg.Zone == "" || cfg.Leither == "" || cfg.AppID == "" || cfg.StateFile == "" || cfg.MaxNodes <= 0 {
		log.Fatal("config needs listen, zone_id, token_file, zone, leither, app_id, max_nodes and state_file")
	}
	if host, _, err := net.SplitHostPort(cfg.Listen); err != nil || !net.ParseIP(host).IsLoopback() {
		log.Fatal("listen must be a loopback address; nginx publishes /node-dns/")
	}
	token, err := os.ReadFile(cfg.TokenFile)
	if err != nil {
		log.Fatal(err)
	}
	r := &registrar{cfg: cfg, token: strings.TrimSpace(string(token)), nodes: map[string]*nodeRecord{}, lastSeen: map[string]time.Time{}, challenges: map[string]*challenge{}, client: &http.Client{Timeout: 90 * time.Second}}
	if data, err := os.ReadFile(cfg.StateFile); err == nil {
		if err := json.Unmarshal(data, &r.nodes); err != nil {
			log.Fatalf("state: %v", err)
		}
	}
	go r.sweep()
	mux := http.NewServeMux()
	mux.HandleFunc("POST /node-dns/v1/register", r.handle(r.register))
	mux.HandleFunc("POST /node-dns/v1/acme", r.handle(r.acme))
	mux.HandleFunc("POST /node-dns/v1/acme-done", r.handle(r.acmeDone))
	log.Printf("lepan-node-dns listening on %s for %s (%d of %d node records)", cfg.Listen, cfg.Zone, len(r.nodes), cfg.MaxNodes)
	server := &http.Server{Addr: cfg.Listen, Handler: mux, ReadHeaderTimeout: 10 * time.Second, WriteTimeout: 3 * time.Minute}
	log.Fatal(server.ListenAndServe())
}

// The same derivation as the identity service's nodeDomainName.
func (r *registrar) name(nodeID string) string {
	sum := sha256.Sum256([]byte(nodeID))
	return strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(sum[:10])) + "." + r.cfg.Zone
}

func validNodeID(id string) bool {
	if len(id) != 27 {
		return false
	}
	for _, c := range id {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

type refusal struct {
	status int
	code   string
}

func (e refusal) Error() string { return e.code }

// A node's request. https_port is the node's HTTPS download port
// (download_https_port); nodes from 0.7.92 do not send it and use 8443.
type nodeRequest struct {
	NodeID    string `json:"node_id"`
	HTTPSPort int    `json:"https_port"`
}

func (r *registrar) handle(op func(nodeRequest) (any, error)) http.HandlerFunc {
	return func(w http.ResponseWriter, req *http.Request) {
		var body nodeRequest
		w.Header().Set("Content-Type", "application/json")
		w.Header().Set("Cache-Control", "no-store")
		if json.NewDecoder(io.LimitReader(req.Body, 4096)).Decode(&body) != nil || !validNodeID(body.NodeID) {
			w.WriteHeader(400)
			_ = json.NewEncoder(w).Encode(map[string]string{"error": "lifedrive.request.invalid_node_id"})
			return
		}
		if body.HTTPSPort == 0 {
			body.HTTPSPort = 8443
		}
		if body.HTTPSPort < 1 || body.HTTPSPort > 65535 {
			w.WriteHeader(400)
			_ = json.NewEncoder(w).Encode(map[string]string{"error": "lifedrive.request.invalid_port"})
			return
		}
		result, err := op(body)
		if err != nil {
			var refused refusal
			if !errors.As(err, &refused) {
				log.Printf("%s %s: %v", req.URL.Path, body.NodeID, err)
				refused = refusal{502, "lifedrive.domain.unavailable"}
			}
			w.WriteHeader(refused.status)
			_ = json.NewEncoder(w).Encode(map[string]string{"error": refused.code})
			return
		}
		_ = json.NewEncoder(w).Encode(result)
	}
}

// ---- register ----

func publicIPv4(address string) string {
	host, _, err := net.SplitHostPort(address)
	if err != nil {
		return ""
	}
	ip := net.ParseIP(host).To4()
	if ip == nil || !ip.IsGlobalUnicast() || ip.IsPrivate() {
		return ""
	}
	// Tailscale/CGNAT 100.64/10 and the benchmark range 198.18/15 are not reachable from the internet.
	if ip[0] == 100 && ip[1] >= 64 && ip[1] <= 127 || ip[0] == 198 && (ip[1] == 18 || ip[1] == 19) {
		return ""
	}
	return ip.String()
}

func (r *registrar) leitherJSON(ctx context.Context, base, path string, query url.Values, out any) error {
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, base+path+"?"+query.Encode(), nil)
	if err != nil {
		return err
	}
	response, err := r.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	data, err := io.ReadAll(io.LimitReader(response.Body, 1<<20))
	if err != nil {
		return err
	}
	if response.StatusCode != 200 {
		return fmt.Errorf("%s: HTTP %d", path, response.StatusCode)
	}
	return json.Unmarshal(data, out)
}

func (r *registrar) entry(ctx context.Context, name string, values url.Values, out any) error {
	values.Set("aid", r.cfg.AppID)
	values.Set("ver", "last")
	values.Set("entry", name)
	var envelope struct {
		Data  json.RawMessage `json:"data"`
		Error any             `json:"error"`
	}
	if err := r.leitherJSON(ctx, r.cfg.Leither, "/entry", values, &envelope); err != nil {
		return err
	}
	if envelope.Error != nil || len(envelope.Data) == 0 {
		return fmt.Errorf("%s answered %v", name, envelope.Error)
	}
	return json.Unmarshal(envelope.Data, out)
}

// The node's advertised public addresses, kept only where Leither there answers
// with this node ID. A forged or stale address can at worst point the name at a
// host without the node's certificate: issuance needs the real node (acme).
func (r *registrar) reachableAddress(ctx context.Context, nodeID string) (string, error) {
	var listed struct {
		Addresses []string `json:"addresses"`
	}
	if err := r.entry(ctx, "node_ips", url.Values{"node_id": {nodeID}}, &listed); err != nil {
		return "", err
	}
	for _, address := range listed.Addresses {
		ip := publicIPv4(address)
		if ip == "" {
			continue
		}
		// Up to three tries: paths into some networks drop a request now and then
		// (AV1 to gen8 lost one in three on 2026-11-16).
		for try := 0; try < 3; try++ {
			probe, cancel := context.WithTimeout(ctx, 8*time.Second)
			var hostID string
			err := r.leitherJSON(probe, "http://"+address, "/getvar", url.Values{"name": {"hostid"}}, &hostID)
			cancel()
			if err == nil && hostID == nodeID {
				return ip, nil
			}
			if err == nil {
				break // another node answers there
			}
		}
	}
	return "", refusal{409, "lifedrive.domain.not_public"}
}

func (r *registrar) register(request nodeRequest) (any, error) {
	nodeID := request.NodeID
	r.mu.Lock()
	if time.Since(r.lastSeen[nodeID]) < registerEvery {
		r.mu.Unlock()
		return nil, refusal{429, "lifedrive.domain.too_often"}
	}
	r.lastSeen[nodeID] = time.Now()
	_, known := r.nodes[nodeID]
	full := !known && len(r.nodes) >= r.cfg.MaxNodes
	r.mu.Unlock()
	if full {
		return nil, refusal{409, "lifedrive.domain.quota"}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	address, err := r.reachableAddress(ctx, nodeID)
	if err != nil {
		return nil, err
	}
	name := r.name(nodeID)
	r.mu.Lock()
	record := r.nodes[nodeID]
	r.mu.Unlock()
	if record == nil || record.Address != address || record.RecordID == "" {
		id, err := r.upsert(ctx, "A", name, address, recordID(record))
		if err != nil {
			return nil, err
		}
		if record == nil {
			record = &nodeRecord{Name: name}
		}
		record.Address, record.RecordID = address, id
		log.Printf("register %s: %s -> %s", nodeID, name, address)
	}
	// Probed before taking the lock: it can take up to 24 seconds.
	https := httpsReachable(ctx, address, request.HTTPSPort)
	r.mu.Lock()
	defer r.mu.Unlock()
	if r.nodes[nodeID] == nil && len(r.nodes) >= r.cfg.MaxNodes {
		return nil, refusal{409, "lifedrive.domain.quota"}
	}
	record.Seen = time.Now()
	r.nodes[nodeID] = record
	if err := r.save(); err != nil {
		return nil, err
	}
	return map[string]any{"name": name, "address": address, "https": https}, nil
}

// Whether the node's HTTPS download port (8443 or its download_https_port) accepts connections from the
// internet. A TCP connection is enough: the node opens the port before it has a
// certificate, and asks for one only when this is true. Three tries, as above.
func httpsReachable(ctx context.Context, ip string, port int) bool {
	for try := 0; try < 3; try++ {
		dialer := net.Dialer{Timeout: 8 * time.Second}
		conn, err := dialer.DialContext(ctx, "tcp", net.JoinHostPort(ip, strconv.Itoa(port)))
		if err == nil {
			conn.Close()
			return true
		}
	}
	return false
}

func recordID(record *nodeRecord) string {
	if record == nil {
		return ""
	}
	return record.RecordID
}

// ---- acme ----

// A DNS-01 value is base64url of a SHA-256 digest: 43 characters.
func validChallengeValue(value string) bool {
	if len(value) != 43 {
		return false
	}
	for _, c := range value {
		if !(c >= 'A' && c <= 'Z' || c >= 'a' && c <= 'z' || c >= '0' && c <= '9' || c == '_' || c == '-') {
			return false
		}
	}
	return true
}

func (r *registrar) acme(request nodeRequest) (any, error) {
	nodeID := request.NodeID
	name := r.name(nodeID)
	r.mu.Lock()
	record := r.nodes[nodeID]
	if record == nil {
		r.mu.Unlock()
		return nil, refusal{409, "lifedrive.domain.not_registered"}
	}
	cutoff := time.Now().Add(-24 * time.Hour).Unix()
	recent := record.Issued[:0]
	for _, at := range record.Issued {
		if at > cutoff {
			recent = append(recent, at)
		}
	}
	record.Issued = recent
	if len(recent) >= acmePerDay {
		r.mu.Unlock()
		return nil, refusal{429, "lifedrive.domain.too_often"}
	}
	record.Issued = append(record.Issued, time.Now().Unix())
	_ = r.save()
	r.mu.Unlock()

	ctx, cancel := context.WithTimeout(context.Background(), 150*time.Second)
	defer cancel()
	// The values come from the node itself, reached by its ID over Leither's
	// node-to-node transport -- never from this request.
	var fetched struct {
		Reply string `json:"reply"`
	}
	if err := r.entry(ctx, "node_dns_fetch", url.Values{"node": {nodeID}}, &fetched); err != nil {
		return nil, fmt.Errorf("node_dns_fetch: %w", err)
	}
	var remote struct {
		Data struct {
			NodeID string   `json:"node_id"`
			Name   string   `json:"name"`
			Values []string `json:"values"`
		} `json:"data"`
	}
	if err := json.Unmarshal([]byte(fetched.Reply), &remote); err != nil {
		return nil, fmt.Errorf("node_dns_challenge reply: %w", err)
	}
	if remote.Data.NodeID != nodeID || remote.Data.Name != name || len(remote.Data.Values) == 0 || len(remote.Data.Values) > 2 {
		return nil, refusal{409, "lifedrive.domain.no_challenge"}
	}
	for _, value := range remote.Data.Values {
		if !validChallengeValue(value) {
			return nil, refusal{409, "lifedrive.domain.no_challenge"}
		}
	}
	r.clearChallenge(ctx, nodeID)
	txtName := "_acme-challenge." + name
	var ids []string
	for _, value := range remote.Data.Values {
		id, err := r.upsert(ctx, "TXT", txtName, value, "")
		if err != nil {
			r.deleteRecords(ctx, ids)
			return nil, err
		}
		ids = append(ids, id)
	}
	r.mu.Lock()
	r.challenges[nodeID] = &challenge{recordIDs: ids, expires: time.Now().Add(challengeLife)}
	r.mu.Unlock()
	if err := r.waitForTXT(ctx, txtName, remote.Data.Values); err != nil {
		return nil, err
	}
	log.Printf("acme %s: %s published", nodeID, txtName)
	return map[string]string{"name": name}, nil
}

func (r *registrar) acmeDone(request nodeRequest) (any, error) {
	nodeID := request.NodeID
	ctx, cancel := context.WithTimeout(context.Background(), time.Minute)
	defer cancel()
	r.clearChallenge(ctx, nodeID)
	return map[string]string{"name": r.name(nodeID)}, nil
}

func (r *registrar) clearChallenge(ctx context.Context, nodeID string) {
	r.mu.Lock()
	c := r.challenges[nodeID]
	delete(r.challenges, nodeID)
	r.mu.Unlock()
	if c != nil {
		r.deleteRecords(ctx, c.recordIDs)
	}
}

// Asks lepan.org's own name servers directly, so Let's Encrypt is not sent to
// validate before Cloudflare serves the record.
func (r *registrar) waitForTXT(ctx context.Context, name string, values []string) error {
	parts := strings.Split(r.cfg.Zone, ".")
	apex := strings.Join(parts[len(parts)-2:], ".")
	servers, err := net.DefaultResolver.LookupNS(ctx, apex)
	if err != nil || len(servers) == 0 {
		return fmt.Errorf("name servers of %s: %v", apex, err)
	}
	server := strings.TrimSuffix(servers[0].Host, ".") + ":53"
	resolver := &net.Resolver{PreferGo: true, Dial: func(ctx context.Context, network, _ string) (net.Conn, error) {
		return (&net.Dialer{Timeout: 5 * time.Second}).DialContext(ctx, network, server)
	}}
	want := append([]string(nil), values...)
	sort.Strings(want)
	for {
		got, _ := resolver.LookupTXT(ctx, name)
		sort.Strings(got)
		if strings.Join(got, ",") == strings.Join(want, ",") {
			return nil
		}
		select {
		case <-ctx.Done():
			return errors.New("TXT record not served in time")
		case <-time.After(3 * time.Second):
		}
	}
}

// ---- upkeep ----

// Expired challenges are removed, and a node not seen for 30 days loses its record.
func (r *registrar) sweep() {
	for range time.Tick(time.Minute) {
		ctx, cancel := context.WithTimeout(context.Background(), 5*time.Minute)
		now := time.Now()
		var expired []string
		var stale []string
		r.mu.Lock()
		for id, c := range r.challenges {
			if now.After(c.expires) {
				expired = append(expired, c.recordIDs...)
				delete(r.challenges, id)
			}
		}
		for id, record := range r.nodes {
			if now.Sub(record.Seen) > recordLifetime {
				stale = append(stale, record.RecordID)
				delete(r.nodes, id)
				log.Printf("expire %s: %s", id, record.Name)
			}
		}
		if len(stale) > 0 {
			_ = r.save()
		}
		r.mu.Unlock()
		r.deleteRecords(ctx, append(expired, stale...))
		cancel()
	}
}

// Caller holds r.mu.
func (r *registrar) save() error {
	data, err := json.MarshalIndent(r.nodes, "", "  ")
	if err != nil {
		return err
	}
	temp, err := os.CreateTemp(filepath.Dir(r.cfg.StateFile), ".state-*")
	if err != nil {
		return err
	}
	defer os.Remove(temp.Name())
	if _, err = temp.Write(data); err == nil {
		err = temp.Sync()
	}
	if closeErr := temp.Close(); err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	return os.Rename(temp.Name(), r.cfg.StateFile)
}

// ---- Cloudflare ----

func (r *registrar) cloudflare(ctx context.Context, method, path string, body any, out any) error {
	var reader io.Reader
	if body != nil {
		data, _ := json.Marshal(body)
		reader = bytes.NewReader(data)
	}
	request, err := http.NewRequestWithContext(ctx, method, "https://api.cloudflare.com/client/v4/zones/"+r.cfg.ZoneID+path, reader)
	if err != nil {
		return err
	}
	request.Header.Set("Authorization", "Bearer "+r.token)
	request.Header.Set("Content-Type", "application/json")
	response, err := r.client.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	var envelope struct {
		Success bool            `json:"success"`
		Errors  json.RawMessage `json:"errors"`
		Result  json.RawMessage `json:"result"`
	}
	if err := json.NewDecoder(io.LimitReader(response.Body, 1<<20)).Decode(&envelope); err != nil {
		return fmt.Errorf("cloudflare %s %s: HTTP %d", method, path, response.StatusCode)
	}
	if !envelope.Success {
		return fmt.Errorf("cloudflare %s %s: %s", method, path, envelope.Errors)
	}
	if out != nil {
		return json.Unmarshal(envelope.Result, out)
	}
	return nil
}

// A record written DNS-only (never proxied: the bytes go straight to the node), TTL 60.
func (r *registrar) upsert(ctx context.Context, kind, name, content, id string) (string, error) {
	body := map[string]any{"type": kind, "name": name, "content": content, "ttl": 60, "proxied": false, "comment": "lepan-node-dns"}
	if kind == "TXT" {
		delete(body, "proxied")
	}
	if id == "" && kind == "A" {
		var existing []struct {
			ID string `json:"id"`
		}
		if err := r.cloudflare(ctx, http.MethodGet, "/dns_records?"+url.Values{"type": {kind}, "name": {name}}.Encode(), nil, &existing); err != nil {
			return "", err
		}
		if len(existing) > 0 {
			id = existing[0].ID
		}
	}
	var result struct {
		ID string `json:"id"`
	}
	if id != "" {
		return id, r.cloudflare(ctx, http.MethodPut, "/dns_records/"+id, body, &result)
	}
	if err := r.cloudflare(ctx, http.MethodPost, "/dns_records", body, &result); err != nil {
		return "", err
	}
	return result.ID, nil
}

func (r *registrar) deleteRecords(ctx context.Context, ids []string) {
	for _, id := range ids {
		if id == "" {
			continue
		}
		if err := r.cloudflare(ctx, http.MethodDelete, "/dns_records/"+id, nil, nil); err != nil {
			log.Printf("delete record %s: %v", id, err)
		}
	}
}
