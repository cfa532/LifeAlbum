// LifeDrive's private identity boundary. It must not share a public origin
// with an unrestricted reverse proxy to Leither.
package main

import (
	"crypto/ecdh"
	"crypto/ed25519"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"flag"
	"fmt"
	"io"
	"log"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strings"
	"sync"
	"syscall"
	"time"
)

type config struct {
	AppVersion    string `json:"app_version,omitempty"`
	Transport     string `json:"transport,omitempty"`
	Listen        string `json:"listen"`
	PublicURL     string `json:"public_url"`
	TLSCert       string `json:"tls_cert"`
	TLSKey        string `json:"tls_key"`
	StateDir      string `json:"state_dir"`
	LeitherRoot   string `json:"leither_root"`
	LeitherBinary string `json:"leither_binary"`
	Upstream      string `json:"upstream"`
	NodeID        string `json:"node_id"`
	AppID         string `json:"app_id"`
	PrivateRight  uint64 `json:"private_right"`
	WebRoot       string `json:"web_root"`
	// Household mode is not enabled without an operator-established network
	// boundary blocking clients from every raw Leither/content endpoint.
	IsolatedUpstream bool `json:"isolated_upstream"`
}
type service struct {
	tunnelKey        *ecdh.PrivateKey
	mu               sync.Mutex
	cfg              config
	state            *state
	runtime          *runtime
	fingerprint      string
	uploads          map[string]upload
	tickets          map[string]ticket
	fatal            bool
	driveLocks       map[string]*sync.Mutex
	uploadBusy       map[string]bool
	uploadAdmissions int
	lastIngress      time.Time
	// commitRequested marks users who asked for their queued backups to be
	// committed now; commitBackoff paces retries per container. See
	// commit_policy.go.
	commitRequested map[string]bool
	commitBackoff   map[string]backoff
	// backupPaths caches which container holds a read path. See
	// resolveBackupOwner.
	backupPaths map[string]cachedContainer
}
type request struct {
	Op     string            `json:"op"`
	NodeID string            `json:"node_id"`
	Nonce  string            `json:"nonce"`
	Time   int64             `json:"time"`
	Values map[string]string `json:"values"`
	Chunk  []byte            `json:"chunk,omitempty"`
}
type upload struct {
	UserID, DeviceID, Handle, Scratch, Target, Kind string
	Area                                            string
	Size, Offset, Expires                           int64
	Local, Accepted, Complete                       bool
	MediaType, ImportedCID                          string
	// AcceptedAt is when the node took responsibility for the file; the commit
	// policy uses the oldest one. Zero for uploads accepted by earlier builds.
	AcceptedAt int64
	// Failed is why conversion stopped for good: the target path already holds
	// different content. The received file is kept and no longer retried.
	Failed string
}

// Backups must survive an overnight suspension. Keep the existing short idle
// window for ordinary uploads and the global admission limit for both areas.
func uploadIdleSeconds(area string) int64 {
	if area == "backups" {
		return 7 * 24 * 60 * 60
	}
	return 30 * 60
}

type ticket struct {
	UserID, DeviceID, Path string
	Area                   string
	Expires                int64
}

func main() {
	configureRoot := flag.String("configure-node", "", "prepare local Leither transport configuration")
	configPath := flag.String("config", "", "private configuration file")
	issueSetup := flag.Bool("issue-setup", false, "write a new one-time setup invitation to stdout, then exit")
	flag.Parse()
	if *configureRoot != "" {
		if err := configureNode(*configureRoot); err != nil {
			log.Fatal(err)
		}
		return
	}
	if err := start(*configPath, *issueSetup); err != nil {
		log.Fatal(err)
	}
}
func start(path string, issue bool) error {
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var cfg config
	if err = json.Unmarshal(data, &cfg); err != nil {
		return err
	}
	if cfg.Transport != "" && cfg.Transport != "leither" {
		return errors.New("unknown household transport")
	}
	public, err := url.Parse(cfg.PublicURL)
	if err != nil || ((cfg.Transport != "leither" && public.Scheme != "https") || (public.Scheme != "http" && public.Scheme != "https")) || public.Host == "" || public.User != nil || public.RawQuery != "" || public.Fragment != "" || (public.Path != "" && public.Path != "/") {
		return errors.New("public_url must be an HTTPS origin")
	}
	upstream, err := url.Parse(cfg.Upstream)
	if err != nil || upstream.Scheme != "http" || (upstream.Hostname() != "127.0.0.1" && upstream.Hostname() != "::1") || upstream.User != nil || upstream.RawQuery != "" || upstream.Fragment != "" {
		return errors.New("upstream must be a loopback HTTP URL")
	}
	if cfg.Transport == "leither" {
		if cfg.Listen != "127.0.0.1:4811" || cfg.PrivateRight != 0 {
			return errors.New("Leither transport requires loopback port 4811 and private_right 0")
		}
	} else if !cfg.IsolatedUpstream {
		return errors.New("household mode requires Leither RPC, /mm and IPFS routes isolated from clients; see README")
	}
	if cfg.StateDir == "" || cfg.LeitherRoot == "" || cfg.LeitherBinary == "" || cfg.NodeID == "" || cfg.AppID == "" || cfg.Listen == "" {
		return errors.New("incomplete identity configuration")
	}
	if err = os.MkdirAll(cfg.StateDir, 0700); err != nil {
		return err
	}
	if err = os.Chmod(cfg.StateDir, 0700); err != nil {
		return err
	}
	lock, err := os.OpenFile(filepath.Join(cfg.StateDir, "service.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if err = syscall.Flock(int(lock.Fd()), syscall.LOCK_EX|syscall.LOCK_NB); err != nil {
		return errors.New("identity service is already running; stop it before issuing setup")
	}
	fingerprint := ""
	if cfg.Transport != "leither" {
		pair, e := tls.LoadX509KeyPair(cfg.TLSCert, cfg.TLSKey)
		if e != nil {
			return e
		}
		sum := sha256.Sum256(pair.Certificate[0])
		fingerprint = hex.EncodeToString(sum[:])
	}
	st, err := loadState(filepath.Join(cfg.StateDir, "state.json"), cfg.NodeID)
	if err != nil {
		return err
	}
	s := &service{cfg: cfg, state: st, fingerprint: fingerprint, uploads: map[string]upload{}, tickets: map[string]ticket{}}
	if err = s.transportKey(); err != nil {
		return err
	}
	s.runtime = newRuntime(cfg)
	if err := s.runtime.prepare(); err != nil {
		return err
	}
	// Add a distinct private backup container to existing accounts. Never move
	// files or reset identity material as part of a software upgrade.
	for _, u := range st.Users {
		if u.State == "active" && u.BackupMID == "" {
			if err := s.runtime.provisionBackups(u); err != nil {
				return err
			}
			u.Revision++
			if err := s.syncUser(u); err != nil {
				return err
			}
		}
	}
	if stored, err := os.ReadFile(filepath.Join(cfg.StateDir, "uploads.json")); err == nil {
		if json.Unmarshal(stored, &s.uploads) != nil {
			return errors.New("invalid upload recovery state")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	}
	if issue {
		if len(st.Users) != 0 {
			return errors.New("node already has users or an interrupted claim; resume it instead")
		}
		st.Invitations = map[string]*invitation{}
		result := s.invite("setup", "", "local")
		if err = s.save(); err != nil {
			return err
		}
		return json.NewEncoder(os.Stdout).Encode(result)
	}
	go s.processStagedUploads()
	go s.expireShares()
	go s.sweepLinkUploads()
	mux := http.NewServeMux()
	if cfg.Transport == "leither" {
		mux.Handle("/ws3/", s.householdRPC())
	}
	mux.HandleFunc("/v1/request", s.handle)
	mux.HandleFunc("/v1/sealed", s.sealed)
	mux.HandleFunc("/v1/file", s.file)
	mux.HandleFunc("/", s.web)
	mux.HandleFunc("/health", func(w http.ResponseWriter, r *http.Request) {
		reply(w, 200, map[string]any{"service": "lifedrive-identity", "version": 1, "node_id": cfg.NodeID})
	})
	server := &http.Server{Addr: cfg.Listen, Handler: s.headers(mux), ReadHeaderTimeout: 10 * time.Second, ReadTimeout: 60 * time.Second, WriteTimeout: 5 * time.Minute, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 8192, TLSConfig: &tls.Config{MinVersion: tls.VersionTLS13}}
	if cfg.Transport == "leither" {
		return server.ListenAndServe()
	}
	return server.ListenAndServeTLS(cfg.TLSCert, cfg.TLSKey)
}
func (s *service) headers(next http.Handler) http.Handler {
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Cache-Control", "no-store")
		w.Header().Set("X-Content-Type-Options", "nosniff")
		w.Header().Set("Referrer-Policy", "no-referrer")
		// No wildcard CORS and no ambient cookies: browser requests must be signed.
		if origin := r.Header.Get("Origin"); origin != "" {
			if origin != strings.TrimRight(s.cfg.PublicURL, "/") {
				http.Error(w, "origin refused", 403)
				return
			}
			w.Header().Set("Access-Control-Allow-Origin", origin)
		}
		if r.Method == "OPTIONS" {
			w.Header().Set("Access-Control-Allow-Headers", "Content-Type,X-LifeDrive-Key,X-LifeDrive-Signature")
			w.Header().Set("Access-Control-Allow-Methods", "POST,GET,HEAD")
			w.WriteHeader(204)
			return
		}
		next.ServeHTTP(w, r)
	})
}
func reply(w http.ResponseWriter, status int, value any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(status)
	_ = json.NewEncoder(w).Encode(value)
}
func failure(w http.ResponseWriter, err error) {
	reply(w, 400, map[string]any{"success": false, "error": map[string]string{"code": err.Error()}})
}
func (s *service) handle(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		w.WriteHeader(405)
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 6*1024*1024))
	if err != nil {
		failure(w, errors.New("request too large"))
		return
	}
	var req request
	if json.Unmarshal(raw, &req) != nil || req.NodeID != s.cfg.NodeID || len(req.Nonce) < 24 || len(req.Nonce) > 128 || req.Time < now()-90 || req.Time > now()+30 {
		failure(w, errors.New("invalid or expired request"))
		return
	}
	pk, err := base64.RawURLEncoding.DecodeString(r.Header.Get("X-LifeDrive-Key"))
	sig, _ := base64.RawURLEncoding.DecodeString(r.Header.Get("X-LifeDrive-Signature"))
	if err != nil || len(pk) != ed25519.PublicKeySize || !ed25519.Verify(pk, append([]byte("lifedrive-request/v1\n"), raw...), sig) {
		failure(w, errors.New("invalid device proof"))
		return
	}
	key := base64.RawURLEncoding.EncodeToString(pk)
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.fatal {
		failure(w, errors.New("identity state unavailable; restart after repairing storage"))
		return
	}
	// Persist nonce consumption before any external side effect. Replays after a
	// crash are rejected, while an operation can resume with a fresh signed nonce.
	for n, expiry := range s.state.Nonces {
		if expiry < now() {
			delete(s.state.Nonces, n)
		}
	}
	nonceKey := digest(key + ":" + req.Nonce)
	if _, exists := s.state.Nonces[nonceKey]; exists {
		failure(w, errors.New("request already used"))
		return
	}
	if len(s.state.Nonces) > 10000 {
		failure(w, errors.New("node busy; retry shortly"))
		return
	}
	s.state.Nonces[nonceKey] = req.Time + 120
	if err = s.save(); err != nil {
		s.fatal = true
		failure(w, errors.New("identity storage unavailable"))
		return
	}
	if req.Values == nil {
		req.Values = map[string]string{}
	}
	result, err := s.dispatch(key, req)
	if saveErr := atomicJSON(filepath.Join(s.cfg.StateDir, "uploads.json"), s.uploads); saveErr != nil {
		s.fatal = true
		failure(w, errors.New("upload recovery storage unavailable"))
		return
	}
	if err != nil {
		failure(w, err)
		return
	}
	// Only successful signed activity renews a browser session. Public health
	// checks and merely leaving a tab open do not keep it alive.
	sessionExpiresAt := int64(0)
	if owner, device := s.findDevice(key); owner != nil && owner.State == "active" {
		refreshBrowserSession(device)
		if device.Platform == "browser" {
			sessionExpiresAt = device.ExpiresAt
		}
	}
	if err = s.save(); err != nil {
		s.fatal = true
		failure(w, errors.New("identity storage unavailable"))
		return
	}
	reply(w, 200, map[string]any{"success": true, "data": result, "session_expires_at": sessionExpiresAt})
}
func require(condition bool, message string) error {
	if !condition {
		return errors.New(message)
	}
	return nil
}
func label(value string) bool {
	return len(strings.TrimSpace(value)) > 0 && len(value) <= 240 && !strings.ContainsAny(value, "\x00\r\n")
}
func (s *service) invite(kind, uid, issuer string) map[string]any {
	id, secret := randomID(), randomID()
	inv := &invitation{ID: id, Kind: kind, SecretHash: digest(secret), UserID: uid, Issuer: issuer, Expires: now() + 600, State: "pending"}
	s.state.Invitations[id] = inv
	identityMID := ""
	if owner := s.state.Users[uid]; owner != nil && kind == "device" {
		identityMID = owner.IdentityMID
	}
	return map[string]any{"type": map[string]string{"setup": "lifedrive-node-setup", "member": "lifedrive-household-invite", "device": "lifedrive-user-identity"}[kind], "version": 1, "node_id": s.cfg.NodeID, "app_id": s.cfg.AppID, "endpoint": s.cfg.PublicURL, "certificate_sha256": s.fingerprint, "transport": s.cfg.Transport, "transport_key": base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), "browser_url": "http://drive.inoku.uk/?n=" + s.cfg.NodeID, "request_id": id, "secret": secret, "expires": inv.Expires, "user_id": uid, "identity_mid": identityMID}
}
func (s *service) binding(u *user, d *device) map[string]any {
	return map[string]any{"user_id": u.ID, "device_id": d.ID, "display_name": u.Name, "label": d.Label, "node_id": s.cfg.NodeID, "app_id": s.cfg.AppID, "drive_mid": u.DriveMID, "backup_mid": u.BackupMID, "identity_mid": u.IdentityMID, "endpoint": s.cfg.PublicURL, "certificate_sha256": s.fingerprint, "transport": s.cfg.Transport, "transport_key": base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), "browser_url": "http://drive.inoku.uk/?n=" + s.cfg.NodeID, "administrator": u.Admin, "manage_devices": d.Manager}
}
func (s *service) dispatch(key string, r request) (any, error) {
	v := r.Values
	u, d := s.findDevice(key)
	switch r.Op {
	case "devices.browser_status":
		return s.browserStatus(key, v)
	case "setup.claim", "member.accept", "devices.request_binding":
		return s.accept(key, r)
	case "recovery.restore":
		return s.restore(key, r.Values)
	case "devices.binding_status":
		inv := s.state.Invitations[v["request_id"]]
		if inv == nil || inv.PublicKey != key {
			return nil, errors.New("binding not found")
		}
		if u != nil && active(d) && u.State == "active" {
			return s.binding(u, d), nil
		}
		return map[string]any{"status": inv.State, "verification_code": digest(inv.ID + key)[:8]}, nil
	}
	if u == nil || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked or not enrolled")
	}
	d.LastSeen = now()
	switch r.Op {
	case "devices.pair_browser":
		return s.pairBrowser(u, d, v)
	case "devices.set_sync_root":
		// A device names only its own folder: one top-level directory.
		root, err := normalizeDirectory(v["path"])
		if err != nil || root == "/" || strings.Count(root, "/") != 1 {
			return nil, errors.New("invalid sync folder")
		}
		if d.SyncRoot != root {
			d.SyncRoot = root
			if err := s.save(); err != nil {
				return nil, err
			}
		}
		return map[string]any{"sync_root": root}, nil
	case "backups.commit":
		// Commit this user's queued backups on the next pass instead of in
		// quiet hours, so the user's other nodes receive them. See
		// commit_policy.go.
		return s.requestCommit(u), nil
	case "identity.get":
		return s.binding(u, d), nil
	case "upload_status":
		area, err := storageArea(v["storage_area"])
		if err != nil {
			return nil, err
		}
		a, ok := s.uploads[v["upload_id"]]
		if !ok || a.UserID != u.ID || a.DeviceID != d.ID || a.Area != area || (!a.Accepted && a.Expires < now()) {
			return nil, errors.New("upload expired or belongs to another device")
		}
		return map[string]any{"upload_id": v["upload_id"], "next_offset": a.Offset, "size": a.Size, "expires": a.Expires, "node_staging": a.Local}, nil
	case "recovery.export":
		if !d.Manager {
			return nil, errors.New("device manager permission required")
		}
		return s.recovery(u, d)
	case "profile_get":
		return map[string]any{"drive_mid": u.DriveMID, "profile_mid": u.IdentityMID, "exists": true, "profile": map[string]any{
			"version": 4, "mid": u.IdentityMID, "display_name": u.Name, "bio": u.Bio,
			"avatar_cid": u.AvatarCID, "avatar_media_type": u.AvatarMediaType,
		}}, nil
	case "profile_set":
		action := v["avatar_action"]
		if !label(v["display_name"]) || len(v["bio"]) > 2000 || (action != "" && action != "keep" && action != "remove") {
			return nil, errors.New("invalid profile")
		}
		u.Name = v["display_name"]
		u.Bio = v["bio"]
		if action == "remove" {
			u.AvatarCID, u.AvatarMediaType = "", ""
		}
		u.Revision++
		if err := s.syncUser(u); err != nil {
			return nil, err
		}
		r.Op = "profile_get"
		return s.dispatch(key, r)
	case "profile_avatar_set":
		// The picture travels as the request's chunk, in one piece: 1.5 MB at most,
		// the limit the browser's picker has always enforced.
		mediaType := v["mime_type"]
		if !label(v["display_name"]) || len(v["bio"]) > 2000 || !avatarMediaType(mediaType) ||
			len(r.Chunk) == 0 || len(r.Chunk) > maxAvatarBytes {
			return nil, errors.New("invalid profile picture")
		}
		// Storing and pinning are node calls; other users must not wait on them.
		s.mu.Unlock()
		cid, err := s.runtime.storeAvatar(u, r.Chunk)
		s.mu.Lock()
		if err != nil {
			return nil, err
		}
		if u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked or not enrolled")
		}
		u.Name = v["display_name"]
		u.Bio = v["bio"]
		u.AvatarCID, u.AvatarMediaType = cid, mediaType
		u.Revision++
		if err := s.syncUser(u); err != nil {
			return nil, err
		}
		r.Op = "profile_get"
		return s.dispatch(key, r)
	case "devices.list":
		list := []*device{}
		for _, other := range u.Devices {
			if other.State == "active" && other.ExpiresAt != 0 && other.ExpiresAt <= now() {
				other.State = "expired"
			}
			list = append(list, other)
		}
		pending := []map[string]any{}
		if d.Manager {
			for _, i := range s.state.Invitations {
				if i.Kind == "device" && i.UserID == u.ID && i.State == "requested" && i.Expires > now() {
					pending = append(pending, map[string]any{"request_id": i.ID, "label": i.Label, "platform": i.Platform, "verification_code": digest(i.ID + i.PublicKey)[:8]})
				}
			}
		}
		return map[string]any{"devices": list, "pending": pending, "current_device_id": d.ID}, nil
	case "devices.invite", "household.invite":
		if !d.Manager || (r.Op == "household.invite" && !u.Admin) {
			return nil, errors.New("device manager permission required")
		}
		for id, i := range s.state.Invitations {
			if i.Expires < now() && i.State != "reserved" {
				delete(s.state.Invitations, id)
			}
		}
		if len(s.state.Invitations) >= 100 {
			return nil, errors.New("too many pending invitations")
		}
		kind := "device"
		if r.Op == "household.invite" {
			kind = "member"
		}
		return s.invite(kind, u.ID, d.ID), nil
	case "devices.approve", "devices.rename", "devices.revoke", "devices.promote", "devices.forget":
		return s.manage(u, d, r)
	case "household.members":
		if !u.Admin {
			return nil, errors.New("household administrator required")
		}
		list := []map[string]any{}
		for _, m := range s.state.Users {
			list = append(list, map[string]any{"user_id": m.ID, "display_name": m.Name, "state": m.State, "administrator": m.Admin})
		}
		return map[string]any{"members": list}, nil
	case "household.suspend", "household.promote":
		if !u.Admin || !d.Manager {
			return nil, errors.New("household administrator required")
		}
		target := s.state.Users[v["user_id"]]
		if target == nil {
			return nil, errors.New("member not found")
		}
		if target.ID == u.ID {
			return nil, errors.New("manage your account from another administrator")
		}
		if r.Op == "household.suspend" {
			unlock := s.lockUser(target)
			defer unlock()
			if s.fatal || u.State != "active" || !active(d) || !u.Admin || !d.Manager {
				return nil, errors.New("household administrator required")
			}
		}
		if r.Op == "household.suspend" {
			target.State = "suspended"
		} else {
			if target.State != "active" {
				return nil, errors.New("member is not active")
			}
			target.Admin = true
		}
		target.Revision++
		s.audit(d.ID, target.ID, r.Op)
		return map[string]any{"updated": true}, s.syncUser(target)
	case "file.ticket":
		if !validPath(v["path"]) {
			// Permit read tickets for one canonical trash item in this user's
			// selected container. Staging paths and arbitrary hidden roots stay
			// inaccessible; mutation path validation is unchanged.
			trash, _, err := normalizeTrashPath(v["path"])
			if err != nil || trash != v["path"] {
				return nil, errors.New("invalid file path")
			}
		}
		for id, t := range s.tickets {
			if t.Expires < now() {
				delete(s.tickets, id)
			}
		}
		if len(s.tickets) > 1000 {
			return nil, errors.New("too many open files")
		}
		token := randomID()
		area, err := storageArea(v["storage_area"])
		if err != nil {
			return nil, err
		}
		if _, err = storageUser(u, area); err != nil {
			return nil, err
		}
		s.tickets[digest(token)] = ticket{UserID: u.ID, DeviceID: d.ID, Path: v["path"], Area: area, Expires: now() + 300}
		if s.cfg.Transport == "leither" {
			return map[string]any{"ticket": token, "expires": now() + 300}, nil
		}
		return map[string]any{"url": s.cfg.PublicURL + "/v1/file?ticket=" + token, "expires": now() + 300}, nil
	case "storage_get", "storage_set_limit":
		if !u.Admin {
			return nil, errors.New("household administrator required")
		}
	}
	return s.entry(u, d, r)
}

func (s *service) accept(key string, r request) (any, error) {
	v := r.Values
	inv := s.state.Invitations[v["request_id"]]
	if inv == nil || inv.SecretHash != digest(v["secret"]) {
		return nil, errors.New("invalid invitation")
	}
	expected := map[string]string{"setup.claim": "setup", "member.accept": "member", "devices.request_binding": "device"}[r.Op]
	if inv.Kind != expected || (inv.PublicKey != "" && inv.PublicKey != key) {
		return nil, errors.New("invitation already claimed")
	}
	if inv.PublicKey == key && inv.State == "active" {
		u, d := s.findDevice(key)
		if u != nil && active(d) && u.State == "active" {
			return s.binding(u, d), nil
		}
		return nil, errors.New("device no longer active")
	}
	if inv.Expires < now() && inv.State != "reserved" {
		return nil, errors.New("invitation expired")
	}
	if !label(v["label"]) || (v["platform"] != "ios" && v["platform"] != "android" && v["platform"] != "browser" && v["platform"] != "desktop") {
		return nil, errors.New("invalid device details")
	}
	if existing, _ := s.findDevice(key); existing != nil && inv.PublicKey == "" {
		return nil, errors.New("generate a new key for this enrollment")
	}
	if inv.Kind != "setup" {
		issuerUser, issuerDevice := s.deviceByID(inv.Issuer)
		if issuerUser == nil || issuerUser.State != "active" || !active(issuerDevice) || !issuerDevice.Manager || (inv.Kind == "member" && !issuerUser.Admin) {
			return nil, errors.New("invitation issuer is no longer authorized")
		}
	}
	inv.PublicKey = key
	inv.Label = v["label"]
	inv.Platform = v["platform"]
	if inv.Kind == "device" {
		inv.State = "requested"
		// The original ten minutes covered sharing the file and importing it.
		// Proof of possession has just bound this invitation to one key, so a
		// copy of the file can no longer enroll anything; what is left is a
		// person walking to a device manager and approving it. That needs its
		// own window. Sharing this one clock meant a request that arrived late
		// was already dead: devices.list hides a pending row once Expires
		// passes and devices.approve refuses it, so the waiting device sat on
		// "approve this on an existing device" with nothing left to approve.
		inv.Expires = now() + 600
		return map[string]any{"status": "requested", "verification_code": digest(inv.ID + key)[:8]}, nil
	}
	if inv.Platform != "ios" && inv.Platform != "android" {
		return nil, errors.New("use the mobile app to create a household user")
	}
	if !label(v["display_name"]) {
		return nil, errors.New("display name required")
	}
	if inv.State != "reserved" {
		if len(s.state.Users) >= 64 {
			return nil, errors.New("household member limit reached")
		}
		if inv.Kind == "setup" && len(s.state.Users) > 0 {
			return nil, errors.New("node already claimed")
		}
		inv.UserID = randomID()
		inv.DeviceID = randomID()
		inv.State = "reserved"
		s.state.Users[inv.UserID] = &user{ID: inv.UserID, Name: v["display_name"], Admin: inv.Kind == "setup", State: "provisioning", Revision: 1, Devices: map[string]*device{inv.DeviceID: {ID: inv.DeviceID, PublicKey: key, Label: inv.Label, Platform: inv.Platform, Manager: true, State: "active", AddedAt: now()}}}
		if err := s.save(); err != nil {
			return nil, err
		}
	}
	u := s.state.Users[inv.UserID]
	if u == nil {
		return nil, errors.New("claim requires local repair")
	}
	if err := s.runtime.provision(u); err != nil {
		return nil, err
	}
	if err := s.runtime.identity(u); err != nil {
		return nil, err
	}
	u.State = "active"
	inv.State = "active"
	if err := s.runtime.identity(u); err != nil {
		u.State = "provisioning"
		inv.State = "reserved"
		if saveErr := s.save(); saveErr != nil {
			return nil, saveErr
		}
		return nil, err
	}
	s.audit(inv.DeviceID, u.ID, "user.created")
	if err := s.save(); err != nil {
		return nil, err
	}
	return s.binding(u, u.Devices[inv.DeviceID]), nil
}
func (s *service) deviceByID(id string) (*user, *device) {
	for _, u := range s.state.Users {
		if d := u.Devices[id]; d != nil {
			return u, d
		}
	}
	return nil, nil
}
func (s *service) manage(u *user, d *device, r request) (any, error) {
	if r.Op == "devices.revoke" {
		unlock := s.lockUser(u)
		defer unlock()
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked or not enrolled")
		}
	}
	// Naming this device does not confer authority over any other enrollment.
	selfRename := r.Op == "devices.rename" && r.Values["device_id"] == d.ID
	if !d.Manager && !selfRename {
		return nil, errors.New("device manager permission required")
	}
	v := r.Values
	if r.Op == "devices.approve" {
		if len(u.Devices) >= 256 {
			return nil, errors.New("device history limit reached; contact the node administrator")
		}
		i := s.state.Invitations[v["request_id"]]
		// An approval that already happened is neither expired nor mismatched,
		// and reporting it as either sends the owner looking for a fault in an
		// invitation that worked.
		if i != nil && i.UserID == u.ID && i.Kind == "device" && i.State == "active" {
			return nil, errors.New("this device was already approved")
		}
		if i == nil || i.UserID != u.ID || i.Kind != "device" || i.State != "requested" || i.Expires < now() || v["verification_code"] != digest(i.ID + i.PublicKey)[:8] {
			return nil, errors.New("binding request expired or verification code differs")
		}
		i.DeviceID = randomID()
		i.State = "active"
		expires := int64(0)
		if i.Platform == "browser" {
			expires = now() + browserSessionIdleSeconds
		}
		u.Devices[i.DeviceID] = &device{ExpiresAt: expires, ID: i.DeviceID, PublicKey: i.PublicKey, Label: i.Label, Platform: i.Platform, Manager: i.Platform != "browser", State: "active", AddedAt: now()}
		s.audit(d.ID, i.DeviceID, r.Op)
	} else if r.Op == "devices.forget" {
		// Deleting the record, not the access: only a device that has already
		// lost access can be forgotten, so this can never be a way to drop an
		// enrolled device without going through the revoke rules above. It
		// exists because the history is what fills the 256-device limit -- a
		// browser re-paired weekly reaches it on its own -- and because the
		// invitation naming the device would otherwise outlive it.
		target := u.Devices[v["device_id"]]
		if target == nil || active(target) {
			return nil, errors.New("device not found")
		}
		if validMID(target.BackupMID) {
			u.RetiredBackupMIDs = append(u.RetiredBackupMIDs, target.BackupMID)
		}
		delete(u.Devices, target.ID)
		for id, i := range s.state.Invitations {
			if i.DeviceID == target.ID {
				delete(s.state.Invitations, id)
			}
		}
		s.dropDeviceWork(u, target.ID)
		s.audit(d.ID, target.ID, r.Op)
	} else {
		target := u.Devices[v["device_id"]]
		if !active(target) {
			return nil, errors.New("device not found")
		}
		switch r.Op {
		case "devices.rename":
			name := strings.TrimSpace(v["label"])
			if !label(name) {
				return nil, errors.New("invalid device name")
			}
			target.Label = name
		case "devices.promote":
			target.Manager = true
		case "devices.revoke":
			managers, phones := 0, 0
			for _, other := range u.Devices {
				if active(other) && other.ID != target.ID {
					if other.Manager {
						managers++
					}
					if mobile(other) {
						phones++
					}
				}
			}
			if managers == 0 || phones == 0 {
				return nil, errors.New("pair a replacement mobile and device manager first")
			}
			target.State = "revoked"
			target.RevokedAt = now()
			s.dropDeviceWork(u, target.ID)
		}
		s.audit(d.ID, target.ID, r.Op)
	}
	u.Revision++
	return map[string]any{"updated": true}, s.syncUser(u)
}

// Everything the node was still holding for a device that has lost access: the
// invitations it issued and never completed, its live tickets, and the uploads
// it had in flight, whose staged bytes discardUpload releases.
func (s *service) dropDeviceWork(u *user, deviceID string) {
	for id, i := range s.state.Invitations {
		if i.Issuer == deviceID && i.State != "active" {
			delete(s.state.Invitations, id)
		}
	}
	for id, t := range s.tickets {
		if t.DeviceID == deviceID {
			delete(s.tickets, id)
		}
	}
	for id, a := range s.uploads {
		if a.DeviceID == deviceID {
			s.discardUpload(id, u, a)
			delete(s.uploads, id)
		}
	}
}

// Caller holds s.mu. Wait for this drive without holding the node-wide state
// lock. Every caller must recheck authority after waiting. Different users'
// drives and immutable reads remain independent of this queue.
func (s *service) lockDrive(mid string) func() {
	if s.driveLocks == nil {
		s.driveLocks = map[string]*sync.Mutex{}
	}
	gate := s.driveLocks[mid]
	if gate == nil {
		gate = &sync.Mutex{}
		s.driveLocks[mid] = gate
	}
	s.mu.Unlock()
	gate.Lock()
	s.mu.Lock()
	return gate.Unlock
}

// Caller holds s.mu. Takes every container gate of one user -- Files before
// backups, the only order anything takes both -- so an operation that changes
// who may write (revocation, suspension, recovery) waits for in-flight changes
// in either container rather than letting one commit after it.
func (s *service) lockUser(u *user) func() {
	unlocks := []func(){s.lockDrive(u.DriveMID)}
	// Backup containers in backupContainers order: devices, then legacy.
	for _, mid := range s.backupContainers(u) {
		if mid != u.DriveMID {
			unlocks = append(unlocks, s.lockDrive(mid))
		}
	}
	return func() {
		for i := len(unlocks) - 1; i >= 0; i-- {
			unlocks[i]()
		}
	}
}

// clientValues drops authority fields a client must never supply; the service
// injects them from the authenticated journal.
func clientValues(values map[string]string) map[string]string {
	v := map[string]string{}
	for k, value := range values {
		switch k {
		case "sid", "owner_sid", "aid", "ver", "drive_mid", "user_id", "identity_mid", "scratch_mid", "target_path", "household_user", "backup_mid", "source_mid", "storage_area":
			continue
		}
		v[k] = value
	}
	return v
}

func serialDriveOperation(op string) bool {
	switch op {
	case "ipfs_pin", "backup_copy_to_files", "folder_create", "object_move", "object_copy", "object_trash", "trash_restore", "object_purge",
		"upload_begin", "upload_write", "upload_complete", "upload_abort":
		return true
	}
	return false
}

// Authorization and upload bookkeeping use s.mu; each drive has its own queue
// across the full staged-tree edit/flush/commit (and rollback). Serializing only
// the final MiMei commit cannot protect a shared staging tree from lost edits.
func (s *service) entry(u *user, d *device, r request) (any, error) {
	if r.Op == "pending_list" || r.Op == "pending_accept" || r.Op == "pending_reject" {
		return s.pendingEntry(u, d, r)
	}
	if r.Op == "share_create" || r.Op == "share_list" || r.Op == "share_revoke" {
		area, err := storageArea(r.Values["storage_area"])
		if err != nil {
			return nil, err
		}
		result, err := s.shareEntry(u, d, r)
		if result != nil {
			result["storage_area"] = area
		}
		return result, err
	}
	allowed := map[string]bool{"health": true, "access_check": true, "drive_open": true, "drive_list": true, "file_get_info": true, "file_read": true, "video_poster": true, "folder_create": true, "object_move": true, "object_copy": true, "backup_copy_to_files": true, "object_trash": true, "trash_list": true, "trash_restore": true, "object_purge": true, "upload_begin": true, "upload_write": true, "upload_complete": true, "upload_abort": true, "storage_get": true, "storage_set_limit": true}
	allowed["ipfs_pin"] = true
	if !allowed[r.Op] {
		return nil, fmt.Errorf("operation %s is not available in household mode", r.Op)
	}
	area, err := storageArea(r.Values["storage_area"])
	if err != nil {
		return nil, err
	}
	if r.Op == "backup_copy_to_files" && area != "files" {
		return nil, errors.New("copy destination must be Files")
	}
	if r.Op == "ipfs_pin" && area != "files" {
		return nil, errors.New("shared files must be saved in Files")
	}
	owner, err := storageUser(u, area)
	if err != nil {
		return nil, err
	}
	if result, handled, err := s.stagedRead(u.ID, area, r.Op, r.Values); handled {
		if result != nil {
			result["storage_area"] = area
		}
		return result, err
	}
	// Backups span each device's container plus the legacy one (after the
	// staged-read check, which needs no container): listings
	// merge them, and every other operation goes to the container holding its
	// path. See backup_containers.go.
	backupsUnion := false
	if area == "backups" && len(s.backupContainers(u)) > 1 {
		switch r.Op {
		case "drive_list", "trash_list":
			backupsUnion = true
		case "object_trash", "trash_restore", "object_purge":
			// A device's folder can exist both in its own container and in the
			// legacy one; removing or restoring it must apply to every copy.
			return s.backupMutationAll(u, d, r.Op, clientValues(r.Values))
		default:
			if path := backupRequestPath(r.Op, r.Values); path != "" {
				if owner, err = s.resolveBackupOwner(u, path); err != nil {
					return nil, err
				}
				if s.fatal || u.State != "active" || !active(d) {
					return nil, errors.New("device access revoked or not enrolled")
				}
			}
		}
	}
	// Local ingestion is independent of the drive/IPFS mutation gate.
	if (r.Op == "upload_begin" && area == "backups" && r.Values["node_staging"] == "1") ||
		(strings.HasPrefix(r.Op, "upload_") && s.uploads[r.Values["upload_id"]].Local) {
		return s.stagedUpload(u, d, area, r)
	}
	if serialDriveOperation(r.Op) {
		// The gate belongs to the container being changed. Files and backups
		// have separate staging trees, so a long backup conversion must not hold
		// up an ordinary Files operation.
		unlock := s.lockDrive(owner.DriveMID)
		defer unlock()
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked or not enrolled")
		}
	}
	if s.stagedMutationPending(u.ID, area, r) {
		return nil, errors.New("This backup is being prepared on your node. Try again shortly.")
	}
	v := clientValues(r.Values)
	id := v["upload_id"]
	if r.Op == "upload_begin" {
		for expiredID, a := range s.uploads {
			if !a.Accepted && a.Expires < now() && !s.uploadBusy[expiredID] {
				if owner := s.state.Users[a.UserID]; owner != nil {
					s.discardUpload(expiredID, owner, a)
				}
				delete(s.uploads, expiredID)
			}
		}
		if s.activeUploadCount()+s.uploadAdmissions >= 64 {
			return nil, errors.New("too many active uploads")
		}
		s.uploadAdmissions++
		defer func() { s.uploadAdmissions-- }()
		v["upload_token"] = randomID()
	}
	if strings.HasPrefix(r.Op, "upload_") && r.Op != "upload_begin" {
		a, ok := s.uploads[id]
		if !ok || a.UserID != u.ID || a.DeviceID != d.ID || a.Area != area || (!a.Accepted && a.Expires < now()) {
			return nil, errors.New("upload expired or belongs to another device")
		}
		v["upload_id"] = a.Handle
		v["scratch_mid"] = a.Scratch
		v["target_path"] = a.Target
		v["size"] = fmt.Sprint(a.Size)
		if r.Op == "upload_write" && (v["offset"] != fmt.Sprint(a.Offset) || len(r.Chunk) == 0 || a.Offset+int64(len(r.Chunk)) > a.Size) {
			return nil, errors.New("invalid upload offset or size")
		}
		if s.uploadBusy == nil {
			s.uploadBusy = map[string]bool{}
		}
		s.uploadBusy[id] = true
		defer func() { delete(s.uploadBusy, id) }()
	}
	// Runtime calls receive immutable authority fields, not mutable journal
	// state. The per-drive gate stays held while other users can use the node.
	op := r.Op
	if op == "backup_copy_to_files" {
		if u.BackupMID == "" {
			return nil, errors.New("backup container unavailable")
		}
		v["source_mid"] = u.BackupMID
		if len(s.backupContainers(u)) > 1 {
			source, err := s.resolveBackupOwner(u, r.Values["source_path"])
			if err != nil {
				return nil, err
			}
			if s.fatal || u.State != "active" || !active(d) {
				return nil, errors.New("device access revoked or not enrolled")
			}
			v["source_mid"] = source.DriveMID
		}
		op = "object_copy"
	}
	var result map[string]any
	if backupsUnion {
		result, err = s.listBackupContainers(u, op, v)
	} else {
		s.mu.Unlock()
		result, err = s.runtime.entry(owner, op, v, r.Chunk)
		s.mu.Lock()
	}
	if err != nil && r.Op == "drive_list" {
		if root, e := normalizeDirectory(r.Values["path"]); e == nil && s.hasStagedDirectory(u.ID, area, root) {
			// Show the queued subtree while marking the committed read as
			// incomplete, rather than treating a transient node failure as empty.
			result = map[string]any{"root_path": root, "objects": []map[string]any{}, "truncated": true}
			err = nil
		}
	}
	if err != nil {
		return nil, err
	}
	switch r.Op {
	case "upload_begin":
		size := int64(-1)
		_, _ = fmt.Sscan(v["size"], &size)
		id = randomID()
		s.uploads[id] = upload{UserID: u.ID, DeviceID: d.ID, Handle: str(result, "upload_id"), Scratch: str(result, "scratch_mid"), Target: str(result, "target_path"), Kind: "file", Area: area, Size: size, Expires: now() + uploadIdleSeconds(area)}
		result["expires_in_seconds"] = uploadIdleSeconds(area)
		result["upload_id"] = id
		delete(result, "scratch_mid")
	case "upload_write":
		// Re-read rather than trust the copy taken before the write: the lock
		// was released across it, so this upload can have been completed or
		// aborted meanwhile. Without the check, the missing entry would be
		// written back as a zero-valued one and the upload would appear to
		// restart from offset zero.
		a, live := s.uploads[id]
		if !live {
			return nil, errors.New("upload expired or belongs to another device")
		}
		a.Offset += int64(len(r.Chunk))
		a.Expires = now() + uploadIdleSeconds(a.Area)
		s.uploads[id] = a
		result["upload_id"] = id
	case "upload_complete", "upload_abort":
		if str(result, "state") != "finalizing" {
			delete(s.uploads, id)
		}
		result["upload_id"] = id
	}
	if r.Op == "drive_list" {
		s.includeStagedUploads(result, u.ID, area, r.Values)
		result["node_staging"] = 1
	}
	result["storage_area"] = area
	return result, nil
}

func validPath(p string) bool {
	if !strings.HasPrefix(p, "/") || len(p) > 4096 || strings.ContainsAny(p, "\x00\\") {
		return false
	}
	for _, part := range strings.Split(p, "/") {
		if part == ".." || part == "." || strings.HasPrefix(part, ".lifedrive-") {
			return false
		}
	}
	return p != "/"
}

// Range reads pass through the service and recheck the device on every bounded
// chunk. Short-lived tickets support platform media players without exposing
// raw MiMei/CID URLs. Tickets are memory-only and die on restart or revocation.
func (s *service) file(w http.ResponseWriter, r *http.Request) {
	if r.Method != "GET" && r.Method != "HEAD" {
		w.WriteHeader(405)
		return
	}
	s.mu.Lock()
	t, ok := s.tickets[digest(r.URL.Query().Get("ticket"))]
	u := s.state.Users[t.UserID]
	if !ok || t.Expires < now() || u == nil || u.State != "active" || !active(u.Devices[t.DeviceID]) {
		s.mu.Unlock()
		w.WriteHeader(403)
		return
	}
	owner, scopeErr := storageUser(u, t.Area)
	if scopeErr == nil && t.Area == "backups" {
		// Releases s.mu, so authority is checked again.
		owner, scopeErr = s.resolveBackupOwner(u, t.Path)
		if scopeErr == nil && (s.fatal || u.State != "active" || !active(u.Devices[t.DeviceID])) {
			scopeErr = errors.New("device access revoked")
		}
	}
	s.mu.Unlock()
	if scopeErr != nil {
		w.WriteHeader(403)
		return
	}
	info, err := s.readStoredFile(owner, t.UserID, t.Area, "file_get_info", map[string]string{"path": t.Path})
	if err != nil {
		w.WriteHeader(404)
		return
	}
	size := number(info["plaintext_size"])
	start, end := int64(0), size-1
	status := 200
	if rangeValue := r.Header.Get("Range"); rangeValue != "" {
		if _, err = fmt.Sscanf(rangeValue, "bytes=%d-%d", &start, &end); err != nil {
			end = size - 1
			if _, err = fmt.Sscanf(rangeValue, "bytes=%d-", &start); err != nil {
				w.WriteHeader(416)
				return
			}
		}
		if start < 0 || end < start || start >= size {
			w.Header().Set("Content-Range", fmt.Sprintf("bytes */%d", size))
			w.WriteHeader(416)
			return
		}
		if end >= size {
			end = size - 1
		}
		status = 206
		w.Header().Set("Content-Range", fmt.Sprintf("bytes %d-%d/%d", start, end, size))
	}
	w.Header().Set("Accept-Ranges", "bytes")
	w.Header().Set("Content-Type", str(info, "media_type"))
	w.Header().Set("Content-Length", fmt.Sprint(end-start+1))
	w.WriteHeader(status)
	if r.Method == "HEAD" {
		return
	}
	for offset := start; offset <= end; {
		if r.Context().Err() != nil {
			return
		}
		count := end - offset + 1
		if count > 524288 {
			count = 524288
		}
		s.mu.Lock()
		stop := s.fatal || u.State != "active" || !active(u.Devices[t.DeviceID]) || t.Expires < now()
		s.mu.Unlock()
		if stop {
			return
		}
		part, e := s.readStoredFile(owner, t.UserID, t.Area, "file_read", map[string]string{"path": t.Path, "start": fmt.Sprint(offset), "count": fmt.Sprint(count)})
		if e != nil {
			return
		}
		bytes, ok := part["bytes"].([]byte)
		if !ok || len(bytes) == 0 {
			return
		}
		if _, e = w.Write(bytes); e != nil {
			return
		}
		offset += int64(len(bytes))
	}
}
