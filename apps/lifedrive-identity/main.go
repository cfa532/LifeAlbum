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
	"sync/atomic"
	"time"
)

type config struct {
	ReviewEnrollment   bool   `json:"review_enrollment,omitempty"`
	AppVersion         string `json:"app_version,omitempty"`
	Transport          string `json:"transport,omitempty"`
	Listen             string `json:"listen"`
	PublicURL          string `json:"public_url"`
	TLSCert            string `json:"tls_cert"`
	TLSKey             string `json:"tls_key"`
	StateDir           string `json:"state_dir"`
	LinkUploadSpool    string `json:"link_upload_spool,omitempty"`
	LeitherRoot        string `json:"leither_root"`
	LeitherBinary      string `json:"leither_binary"`
	Upstream           string `json:"upstream"`
	NodeID             string `json:"node_id"`
	AppID              string `json:"app_id"`
	PrivateRight       uint64 `json:"private_right"`
	WebRoot            string `json:"web_root"`
	PhotoUploadURL     string `json:"photo_upload_url,omitempty"`
	PhotoUploadListen  string `json:"photo_upload_listen,omitempty"`
	PhotoUploadTLSMode string `json:"photo_upload_tls_mode,omitempty"`
	PhotoUploadACMETOS bool   `json:"photo_upload_acme_terms_accepted,omitempty"`
	PhotoUploadTLSCert string `json:"photo_upload_tls_cert,omitempty"`
	PhotoUploadTLSKey  string `json:"photo_upload_tls_key,omitempty"`
	// The HTTPS download relay (download_relay.go); empty means the defaults there.
	// TCP port of the HTTPS download relay; 0 means 8443. Set it when 8443 is
	// taken or cannot be forwarded on the owner's router.
	DownloadHTTPSPort int    `json:"download_https_port,omitempty"`
	DownloadHTTPSCert string `json:"download_https_cert,omitempty"`
	DownloadHTTPSKey  string `json:"download_https_key,omitempty"`
	// A lepan.org name and certificate for a node reachable from the internet
	// (node_domain.go); nil means on.
	NodeDomain          *bool  `json:"node_domain,omitempty"`
	NodeDomainRegistrar string `json:"node_domain_registrar,omitempty"`
	// Household mode is not enabled without an operator-established network
	// boundary blocking clients from every raw Leither/content endpoint.
	IsolatedUpstream bool `json:"isolated_upstream"`
}
type service struct {
	photoReady      bool         // guarded by mu once the listener starts
	domainMu        sync.Mutex   // guards domainChallenge
	domainChallenge []string     // DNS-01 values of an issuance in progress (node_domain.go)
	relayPort       atomic.Int32 // port of the HTTPS download relay (download_relay.go); 0 while it is off
	tunnelKey       *ecdh.PrivateKey
	mu              sync.Mutex
	cfg             config
	state           *state
	runtime         *runtime
	fingerprint     string
	uploads         map[string]upload
	tickets         map[string]ticket
	fatal           bool
	driveLocks      map[string]*sync.Mutex
	uploadBusy      map[string]bool
	// The upload journal as last written, so an unchanged one is not rewritten.
	uploadsOnDisk []byte
	// state.json as last written, so an unchanged state is not rewritten.
	stateOnDisk []byte
	// Nonces of upload_write requests. Kept in memory only: see handle.
	chunkNonces      map[string]int64
	uploadAdmissions int
	// Scratch creation runs outside mu. Count those admissions until they
	// become journaled link uploads.
	linkUploadAdmissions int
	linkBatchWake        chan struct{}
	lastIngress          time.Time
	// commitWake wakes the catalog worker when there is work for it.
	commitWake       chan struct{}
	migrating        map[string]bool
	networkBusy      int
	networkShareBusy int
	// Share-link download streams in progress; see admitDownloadStream.
	downloadStreams  map[*downloadStream]bool
	networkDownloads map[string]*networkDownload
	// Whole-tree network-drive copies the node runs on its own; see
	// network_folder_job.go.
	importJobs map[string]*importJob
	// Videos the node converts to MP4, one at a time; see video_convert.go.
	convertJobs           map[string]*convertJob
	convertSlot           chan struct{}
	shareJobs             map[string]*shareCreation // guarded by mu; see share_creation.go
	driveDownloads        map[string]*driveDownload // Files and Backups ZIPs; see drive_downloads.go
	networkDiscoveryBusy  bool
	networkDiscoveryCache *networkDiscoveryResult
	// One mounted SMB session per drive, shared by foreground reads, listings
	// and public live-share reads; see network_smb_pool.go.
	smb networkSMBPool
	// Read requests persist nonce consumption and session renewal at most once
	// per readStateSaveInterval; see saveReadState. Guarded by mu.
	readStateSaved   time.Time
	readStatePending bool
}
type request struct {
	Op        string            `json:"op"`
	NodeID    string            `json:"node_id"`
	Nonce     string            `json:"nonce"`
	Time      int64             `json:"time"`
	ExpiresAt int64             `json:"expires_at,omitempty"`
	Values    map[string]string `json:"values"`
	Chunk     []byte            `json:"chunk,omitempty"`
	// ChunkSHA256 (base64url) is how a binary chunk is covered by the device
	// signature without being inside the signed JSON: the chunk travels as a
	// binary argument beside the packet, and the signed body names its digest.
	ChunkSHA256 string `json:"chunk_sha256,omitempty"`
	// arrived is when handle received the request; zero for requests this
	// service makes itself. Upload completion measures its reply deadline from it.
	arrived time.Time
}
type upload struct {
	ChatRevision int64 `json:"chat_revision,omitempty"`
	// Network imports use the same private ingress and IPFS/catalog commit path
	// as uploads. These fields bind each bounded read to its original source.
	NetworkDriveID, NetworkSourcePath, NetworkSourceVersion, NetworkConnection string

	UploadToken                                     string
	ExpectedCID                                     string
	TargetParentID                                  string
	ContentGeneration                               uint64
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
	// CommittedRevision is the catalog revision that recorded the upload. The
	// staged bytes are kept until a verified catalog backup contains it.
	CommittedRevision uint64
}

// How long an unfinished upload may receive no bytes before expireIdleUploads
// frees it. This only cleans up after a sender that never came back, whatever
// its device; deciding that a transfer has stalled is the client's job. The
// window leaves time to resume after a suspension, and backups must survive an
// overnight one.
func uploadIdleSeconds(area string) int64 {
	if area == "backups" {
		return 7 * 24 * 60 * 60
	}
	return 30 * 60
}

type ticket struct {
	CID                    string
	Generation             uint64
	UserID, DeviceID, Path string
	Area                   string
	Expires                int64
}

func main() {
	configureRoot := flag.String("configure-node", "", "prepare local Leither transport configuration")
	configPath := flag.String("config", "", "private configuration file")
	photoOrigin := flag.String("configure-photo-upload", "", "configure an HTTPS photo origin, or auto for this node's nodes.lepan.org address")
	photoACME := flag.String("configure-photo-acme", "", "configure automatic HTTPS for a photo origin, or auto for this node's nodes.lepan.org address")
	acceptACMETerms := flag.Bool("agree-acme-terms", false, "accept the ACME certificate authority subscriber agreement")
	photoHostname := flag.Bool("photo-upload-hostname", false, "print this node's managed Photos hostname without changing configuration")
	photoListen := flag.String("photo-upload-listen", "0.0.0.0:8443", "dedicated photo TLS listener address")
	photoCert := flag.String("photo-upload-cert", "", "absolute path to the public TLS full chain")
	photoKey := flag.String("photo-upload-key", "", "absolute path to the node-local TLS private key")
	issueSetup := flag.Bool("issue-setup", false, "write a new one-time setup invitation to stdout, then exit")
	issueRecovery := flag.String("issue-device-recovery", "", "issue a one-time phone reconnect invitation for an existing user ID or unique name; service must be stopped")
	issueReview := flag.String("issue-review", "", "issue a reusable invitation for a new isolated demo user; review_enrollment must be enabled")
	inspectContent := flag.Bool("inspect-drive-content", false, "report content container counts and version history without reading file contents")
	resetContent := flag.String("reset-drive-content", "", "delete all LifeDrive Files, Backups, shares and uploads on this exact node ID; service must be stopped")
	resetMode := flag.String("reset-mode", "rebuild", "after reset: rebuild existing backups, or empty until each device resumes")
	markReset := flag.String("record-completed-reset", "", "record a previously completed content.reset event on this exact node, without deleting content")
	flag.Parse()
	if *issueRecovery != "" && (*configureRoot != "" || *inspectContent || *resetContent != "" || *markReset != "") {
		log.Fatal("issue a phone reconnect invitation separately from other maintenance operations")
	}
	if *photoHostname {
		if *photoOrigin != "" || *photoACME != "" || *configureRoot != "" || *issueSetup || *issueReview != "" || *issueRecovery != "" || *inspectContent || *resetContent != "" || *markReset != "" {
			log.Fatal("print the photo hostname separately from other maintenance operations")
		}
		host, err := configuredPhotoHostname(*configPath)
		if err != nil {
			log.Fatal(err)
		}
		fmt.Println(host)
		return
	}
	if *photoOrigin != "" && *photoACME != "" {
		log.Fatal("choose automatic ACME or existing certificate files for photo HTTPS")
	}
	if *photoACME != "" {
		if *configureRoot != "" || *issueSetup || *issueReview != "" || *issueRecovery != "" || *inspectContent || *resetContent != "" || *markReset != "" {
			log.Fatal("configure photo uploads separately from other maintenance operations")
		}
		if *photoCert != "" || *photoKey != "" {
			log.Fatal("automatic photo HTTPS manages its own certificate and key")
		}
		if err := configurePhotoACME(*configPath, *photoACME, *photoListen, *acceptACMETerms); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *photoOrigin != "" {
		if *configureRoot != "" || *issueSetup || *issueReview != "" || *issueRecovery != "" || *inspectContent || *resetContent != "" || *markReset != "" {
			log.Fatal("configure photo uploads separately from other maintenance operations")
		}
		if *acceptACMETerms {
			log.Fatal("-agree-acme-terms is only used with -configure-photo-acme")
		}
		if err := configurePhotoUpload(*configPath, *photoOrigin, *photoListen, *photoCert, *photoKey); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *markReset != "" {
		if err := resetDriveContent(*configPath, *markReset, *resetMode, true); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *inspectContent {
		if err := inspectDriveContent(*configPath); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *resetContent != "" {
		if err := resetDriveContent(*configPath, *resetContent, *resetMode, false); err != nil {
			log.Fatal(err)
		}
		return
	}
	if *configureRoot != "" {
		if err := configureNode(*configureRoot); err != nil {
			log.Fatal(err)
		}
		return
	}
	if (*issueSetup && (*issueReview != "" || *issueRecovery != "")) || (*issueReview != "" && *issueRecovery != "") {
		log.Fatal("choose setup, review enrollment, or device recovery")
	}
	if err := start(*configPath, *issueSetup, *issueReview, *issueRecovery); err != nil {
		log.Fatal(err)
	}
}
func start(path string, issue bool, reviewName string, recoveryUser ...string) error {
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
	if cfg.DownloadHTTPSPort < 0 || cfg.DownloadHTTPSPort > 65535 {
		return errors.New("download_https_port must be a TCP port (1-65535), or omitted for 8443")
	}
	if cfg.StateDir == "" || cfg.LeitherRoot == "" || cfg.LeitherBinary == "" || cfg.NodeID == "" || cfg.AppID == "" || cfg.Listen == "" {
		return errors.New("incomplete identity configuration")
	}
	if cfg.LinkUploadSpool != "" {
		info, err := os.Stat(cfg.LinkUploadSpool)
		if !filepath.IsAbs(cfg.LinkUploadSpool) || err != nil || !info.IsDir() {
			return errors.New("link_upload_spool must be an existing absolute directory")
		}
	}
	// Use the Leither actually running for this node, not the paths saved
	// when the node was configured. The state directory stays as configured:
	// it is this service's own data, and following a moved root to a
	// different directory could start an empty household.
	if err = discoverLeither(&cfg); err != nil {
		return err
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
	if err = lockFileExclusive(lock); err != nil {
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
	if _, err := os.Stat(filepath.Join(cfg.StateDir, "content-reset.json")); !errors.Is(err, os.ErrNotExist) {
		return errors.New("content reset is unfinished; complete the node-local reset before starting")
	}
	s := &service{cfg: cfg, state: st, fingerprint: fingerprint, uploads: map[string]upload{}, tickets: map[string]ticket{}, commitWake: make(chan struct{}, 1)}
	if err = s.transportKey(); err != nil {
		return err
	}
	s.runtime = newRuntime(cfg)
	s.runtime.importDone = s.wakeCommits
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
		s.uploadsOnDisk = stored
		s.restoreUploadProgress()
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
	if reviewName != "" {
		return s.issueReview(reviewName)
	}
	if len(recoveryUser) > 0 && recoveryUser[0] != "" {
		return s.issueDeviceRecovery(recoveryUser[0])
	}
	// Reconcile staging before accepting new transfers or starting either worker.
	s.sweepIngress()
	s.linkBatchWake = make(chan struct{}, 1)
	photoServer, err := s.startPhotoUploadServer()
	if err != nil {
		// An optional Photos endpoint must not take ordinary Files, pairing or
		// encrypted backup offline if its certificate or port needs repair.
		log.Printf("Photo uploads unavailable; ordinary service continues: %v", err)
	}
	if photoServer != nil {
		defer photoServer.Close()
	}
	stopWeChat := manageWeChatReceiver(cfg)
	defer stopWeChat()
	go s.catalogWorker()
	go s.linkBatchWorker()
	go s.downloadRelay()
	go s.nodeDomainWorker()
	go s.expireShares()
	go s.sweepLinkUploads()
	go s.smbSweep()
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

// Requests whose only effect is what they return to the caller. Their nonce
// consumption and incidental bookkeeping (last-seen, browser-session renewal)
// still dirty state.json, but nothing outside the process observes them, so
// the write can be coalesced instead of fsynced ahead of every chunk of a
// fullscreen media download.
func volatileReadRequest(op string) bool {
	switch op {
	case "network.list", "network.browse", "network.read", "network.preview", "network.previews", "network.download_status",
		"file_read", "file_get_info", "file.ticket", "access_check",
		"drive_list", "drive_search", "trash_list", "thumbnails", "video_poster",
		"identity.get", "profile_get", "content.state", "storage_get",
		"upload_status", "share_list", "share_status", "pending_list", "devices.list", "household.members", "video.convert_failures":
		return true
	}
	return false
}

const readStateSaveInterval = 5 * time.Second

// saveReadState writes read-request state at most once per interval. Within
// the interval the changes stay in memory and a trailing flush persists them,
// so a crash can only re-expose what the interval already accepted for
// upload_write chunks: a read replayed once more, still authorized and
// idempotent. Mutations keep their fsync-ahead-of-side-effect write.
func (s *service) saveReadState() error {
	now := time.Now()
	if now.Sub(s.readStateSaved) >= readStateSaveInterval {
		s.readStateSaved = now
		s.readStatePending = false
		return s.save()
	}
	if !s.readStatePending {
		s.readStatePending = true
		time.AfterFunc(readStateSaveInterval, s.flushReadState)
	}
	return nil
}

func (s *service) flushReadState() {
	s.mu.Lock()
	defer s.mu.Unlock()
	if s.fatal || !s.readStatePending {
		return
	}
	s.readStateSaved = time.Now()
	s.readStatePending = false
	if err := s.save(); err != nil {
		s.fatal = true
		log.Printf("read-state flush failed: %v", err)
	}
}

// Closes pooled SMB sessions that have been idle; see network_smb_pool.go.
func (s *service) smbSweep() {
	for now := range time.Tick(networkSMBSweepEvery) {
		s.smb.sweep(now)
	}
}

func (s *service) handle(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		w.WriteHeader(405)
		return
	}
	arrived := time.Now()
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 6*1024*1024))
	if err != nil {
		log.Printf("request refused: request too large")
		failure(w, errors.New("request too large"))
		return
	}
	var req request
	if json.Unmarshal(raw, &req) != nil || req.NodeID != s.cfg.NodeID || len(req.Nonce) < 24 || len(req.Nonce) > 128 {
		log.Printf("request refused: unreadable or for another node")
		failure(w, errors.New("invalid or expired request"))
		return
	}
	req.arrived = arrived
	currentTime := now()
	// A refusal here comes before dispatch, so the "request op=... failed" log
	// below never saw it: a client that stalled and was then turned away (for
	// example a signature older than 90 s) left no trace on the node. The age is
	// how long ago the device signed it, which separates a request that waited
	// too long on its way here from a device with a wrong clock.
	refuse := func(err error) {
		log.Printf("request op=%s refused: %v age=%ds", req.Op, err, currentTime-req.Time)
		failure(w, err)
	}
	validUntil := req.Time + 90
	if req.ExpiresAt != 0 {
		// iOS may defer an already-signed background upload. Only a backup
		// chunk may opt into this bounded window; authorization, upload-owner,
		// content-generation and offset checks still apply at execution time.
		if req.Op != "upload_write" || req.Values["storage_area"] != "backups" ||
			req.Time < currentTime-900 || req.Time > currentTime+30 ||
			req.ExpiresAt < req.Time || req.ExpiresAt > req.Time+900 {
			refuse(errors.New("invalid or expired request"))
			return
		}
		validUntil = req.ExpiresAt
	}
	if req.Time > currentTime+30 || (req.ExpiresAt == 0 && req.Time < currentTime-90) || validUntil < currentTime {
		refuse(errors.New("invalid or expired request"))
		return
	}
	pk, err := base64.RawURLEncoding.DecodeString(r.Header.Get("X-LifeDrive-Key"))
	sig, _ := base64.RawURLEncoding.DecodeString(r.Header.Get("X-LifeDrive-Signature"))
	if err != nil || len(pk) != ed25519.PublicKeySize || !ed25519.Verify(pk, append([]byte("lifedrive-request/v1\n"), raw...), sig) {
		refuse(errors.New("invalid device proof"))
		return
	}
	key := base64.RawURLEncoding.EncodeToString(pk)
	// A chunk delivered beside the sealed packet counts only if the signed body
	// names its digest; otherwise anyone able to replace the argument could
	// substitute different bytes under a valid signature.
	binaryChunk, _ := r.Context().Value(plainChunkKey{}).([]byte)
	switch {
	case req.ChunkSHA256 == "" && binaryChunk != nil, req.ChunkSHA256 != "" && (len(req.Chunk) != 0 || len(binaryChunk) == 0):
		refuse(errors.New("invalid chunk"))
		return
	case req.ChunkSHA256 != "":
		sum := sha256.Sum256(binaryChunk)
		if base64.RawURLEncoding.EncodeToString(sum[:]) != req.ChunkSHA256 {
			refuse(errors.New("invalid chunk"))
			return
		}
		req.Chunk = binaryChunk
	}
	s.mu.Lock()
	defer s.mu.Unlock()
	// A stall can sit on the way to this service (the client's queue, Leither's
	// one call per application) or behind this lock. Log the split for any slow
	// request so the next stall says which.
	lockWait := time.Since(arrived)
	defer func() {
		if total := time.Since(arrived); total > 10*time.Second {
			log.Printf("request op=%s slow: total=%s lock_wait=%s age_at_arrival=%ds",
				req.Op, total.Round(time.Millisecond), lockWait.Round(time.Millisecond), currentTime-req.Time)
		}
	}()
	if s.fatal {
		refuse(errors.New("identity state unavailable; restart after repairing storage"))
		return
	}
	// Persist nonce consumption before any external side effect. Replays after a
	// crash are rejected, while an operation can resume with a fresh signed nonce.
	//
	// upload_write is the exception: it is the one request sent once per chunk,
	// and persisting its nonce cost two fsynced state writes per chunk. Its
	// nonces stay in memory, which still rejects a replay while the process
	// lives. A replay after a restart can only re-send a chunk the device itself
	// signed, and the offset check rejects it unless that exact chunk never
	// reached the disk, in which case writing it completes the original intent.
	nonces := s.state.Nonces
	if req.Op == "upload_write" {
		if s.chunkNonces == nil {
			s.chunkNonces = map[string]int64{}
		}
		nonces = s.chunkNonces
	}
	for n, expiry := range nonces {
		if expiry < now() {
			delete(nonces, n)
		}
	}
	nonceKey := digest(key + ":" + req.Nonce)
	if _, exists := nonces[nonceKey]; exists {
		refuse(errors.New("request already used"))
		return
	}
	if len(nonces) > 10000 {
		refuse(errors.New("node busy; retry shortly"))
		return
	}
	// Keep the nonce until after this particular signed request expires.
	nonces[nonceKey] = validUntil + 30
	if req.Op != "upload_write" {
		if volatileReadRequest(req.Op) {
			// A read's only side effect is bytes returned to the caller, so its
			// nonce needs no fsync before the reply; see saveReadState.
			if err = s.saveReadState(); err != nil {
				s.fatal = true
				refuse(errors.New("identity storage unavailable"))
				return
			}
		} else if err = s.save(); err != nil {
			s.fatal = true
			refuse(errors.New("identity storage unavailable"))
			return
		}
	}
	if req.Values == nil {
		req.Values = map[string]string{}
	}
	result, err := s.dispatch(key, req)
	respond := func(status int, value map[string]any) {
		if u, d := s.findDevice(key); u != nil && u.State == "active" && active(d) {
			value["content_generation"] = fmt.Sprint(u.ContentGeneration)
			value["content_reset_mode"] = u.ContentResetMode
		}
		reply(w, status, value)
	}
	if saveErr := s.saveUploads(); saveErr != nil {
		failure(w, saveErr)
		return
	}
	if err != nil {
		// A failed operation is otherwise invisible on the node: the client
		// receives the code, and the web page shows only a generic message.
		log.Printf("request op=%s failed: %v", req.Op, err)
		respond(400, map[string]any{"success": false, "error": map[string]string{"code": err.Error()}})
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
	// A read reaches here having changed only its nonce, last-seen time and session
	// expiry, so it coalesces like its nonce write above. This save holds s.mu, and
	// fsyncing on every read made all requests queue behind a slow state disk.
	if volatileReadRequest(req.Op) {
		err = s.saveReadState()
	} else {
		err = s.save()
	}
	if err != nil {
		s.fatal = true
		failure(w, errors.New("identity storage unavailable"))
		return
	}
	respond(200, map[string]any{"success": true, "data": result, "session_expires_at": sessionExpiresAt})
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
	return map[string]any{"type": map[string]string{"setup": "lifedrive-node-setup", "member": "lifedrive-household-invite", "device": "lifedrive-user-identity"}[kind], "version": 1, "node_id": s.cfg.NodeID, "app_id": s.cfg.AppID, "endpoint": s.cfg.PublicURL, "certificate_sha256": s.fingerprint, "transport": s.cfg.Transport, "transport_key": base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), "browser_url": "http://drive.lepan.org/?n=" + s.cfg.NodeID, "request_id": id, "secret": secret, "expires": inv.Expires, "user_id": uid, "identity_mid": identityMID}
}
func (s *service) binding(u *user, d *device) map[string]any {
	return map[string]any{"user_id": u.ID, "device_id": d.ID, "display_name": u.Name, "label": d.Label, "node_id": s.cfg.NodeID, "app_id": s.cfg.AppID, "drive_mid": u.DriveMID, "backup_mid": u.BackupMID, "identity_mid": u.IdentityMID, "endpoint": s.cfg.PublicURL, "certificate_sha256": s.fingerprint, "transport": s.cfg.Transport, "transport_key": base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), "browser_url": "http://drive.lepan.org/?n=" + s.cfg.NodeID, "administrator": u.Admin, "manage_devices": d.Manager}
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
	if contentMutation(r.Op) && v["content_generation"] != fmt.Sprint(u.ContentGeneration) && !(u.ContentGeneration == 0 && v["content_generation"] == "") {
		return nil, errors.New("content_generation_changed: refresh this drive with an updated LifeDrive app")
	}
	if v["storage_area"] == "backups" && serialDriveOperation(r.Op) && u.ContentResetMode == "empty" && d.BackupResumeGeneration != u.ContentGeneration {
		return nil, errors.New("backups_paused_after_reset: tap Sync now to resume")
	}
	switch r.Op {
	case "network.share_create":
		return s.createNetworkShare(u, d, r.Values)
	case "network.download":
		return s.ownerNetworkDownload(u, d, r.Values)
	case "network.download_status":
		return s.networkDownloadStatus(u, d, r.Values)
	case "network.download_cancel":
		return s.cancelNetworkDownload(u, d, r.Values)
	case "network.import", "network.import_step":
		return s.networkImport(u, d, r)
	case "network.import_folder":
		return s.networkImportFolder(u, d, r)
	case "network.import_status":
		return s.networkImportStatus(u, d, r)
	case "video.convert":
		return s.convertVideo(u, d, r)
	case "video.convert_failures":
		return map[string]any{"failures": append([]convertFailure{}, u.ConvertFailures...)}, nil
	case "video.convert_dismiss":
		return s.dismissConvertFailure(u, r)
	case "network.list", "network.add", "network.remove", "network.rename", "network.browse", "network.read", "network.preview", "network.previews", "network.discover", "network.shares":
		return s.networkOperation(u, d, r)
	case "photos.configure", "photos.prepare", "photos.receipt", "photos.status":
		return s.photoBackupOperation(u, d, r)
	case "content.state":
		return map[string]any{"generation": fmt.Sprint(u.ContentGeneration), "mode": u.ContentResetMode}, nil
	case "backups.resume":
		d.BackupResumeGeneration = u.ContentGeneration
		return map[string]any{"resumed": true}, s.save()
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
		// Back the catalog up now rather than when this user's writes pause,
		// so other nodes receive recent backups sooner.
		files, bytes := 0, int64(0)
		for _, a := range s.uploads {
			if a.Local && a.Accepted && a.Failed == "" && a.UserID == u.ID && a.Area == "backups" {
				files++
				bytes += a.Size
			}
		}
		s.runtime.requestPublish(u)
		s.wakeCommits()
		return map[string]any{"requested": files > 0, "queued_files": files, "queued_bytes": bytes}, nil
	case "identity.get":
		return s.binding(u, d), nil
	case "upload_status":
		area, err := storageArea(v["storage_area"])
		if err != nil {
			return nil, err
		}
		a, ok := s.uploads[v["upload_id"]]
		if !ok && u.CatalogMID != "" {
			result, err := s.catalogUploadReceipt(u, d.ID, v["upload_id"])
			if err == nil && str(result, "storage_area") == area {
				object, _ := result["object"].(map[string]any)
				size := number(object["plaintext_size"])
				return map[string]any{"upload_id": v["upload_id"], "next_offset": size, "size": size, "node_staging": true, "expires": now() + uploadIdleSeconds(area)}, nil
			}
		}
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
			if !(i.Review && i.Expires == 0) && i.Expires < now() && i.State != "reserved" {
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
		// Bind the ticket to the file's content as resolved now; a later
		// replacement at the same path is not served under this ticket.
		if err = s.ensureCatalog(u); err != nil {
			return nil, err
		}
		owner := *u
		owner.Devices = nil
		cid := ""
		s.mu.Unlock()
		err = s.runtime.readCatalog(&owner, func(ix *catalogIndex) error {
			object, e := catalogResolve(ix, area, v["path"])
			if e != nil || object.Kind == "folder" {
				return errors.New("lifedrive.file.not_found")
			}
			cid = object.CID
			return nil
		})
		s.mu.Lock()
		if err != nil {
			return nil, err
		}
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked")
		}
		if expected := v["content_id"]; expected != "" && expected != cid {
			return nil, errors.New("lifedrive.file.content_changed")
		}
		s.tickets[digest(token)] = ticket{CID: cid, Generation: u.ContentGeneration, UserID: u.ID, DeviceID: d.ID, Path: v["path"], Area: area, Expires: now() + 300}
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
	if inv.Review {
		return s.acceptReview(inv, key, r)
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
	if inv.NodeRecovery {
		return s.acceptDeviceRecovery(inv, key, r)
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
	if err := s.prepareFirstFiles(u); err != nil {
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
		case "catalog_cid", "content_generation", "sid", "owner_sid", "aid", "ver", "drive_mid", "user_id", "identity_mid", "scratch_mid", "target_path", "household_user", "backup_mid", "source_mid", "source_cid", "storage_area":
			continue
		}
		v[k] = value
	}
	return v
}

func contentMutation(op string) bool {
	return op == "network.import" || op == "network.import_step" || op == "network.import_folder" || op == "video.convert" || serialDriveOperation(op) || op == "backups.resume" || op == "backups.commit" || op == "share_create" || op == "share_revoke" || op == "pending_accept" || op == "pending_reject"
}

func serialDriveOperation(op string) bool {
	switch op {
	case "chat.delete", "ipfs_pin", "backup_copy_to_files", "folder_create", "object_move", "object_copy", "object_trash", "trash_restore", "object_purge",
		"upload_begin", "upload_write", "upload_complete", "upload_abort":
		return true
	}
	return false
}

// Authorization and upload bookkeeping use s.mu; each drive has its own queue
// across the full staged-tree edit/flush/commit (and rollback). Serializing only
// the final MiMei commit cannot protect a shared staging tree from lost edits.
func (s *service) entry(u *user, d *device, r request) (any, error) {
	area, err := storageArea(r.Values["storage_area"])
	if err != nil {
		return nil, err
	}
	// Node operations touch no drive content.
	if r.Op == "health" || r.Op == "access_check" || r.Op == "storage_get" || r.Op == "storage_set_limit" {
		owner, err := storageUser(u, area)
		if err != nil {
			return nil, err
		}
		s.mu.Unlock()
		result, err := s.runtime.entry(owner, r.Op, clientValues(r.Values), nil)
		s.mu.Lock()
		if result != nil {
			result["storage_area"] = area
			// Downloads leave through the HTTPS download relay (download_relay.go): folder and selection
			// ZIPs, and one file on its own streamed as itself. Separate flags: clients test the first
			// for exactly 1.
			if r.Op == "health" && s.relayPort.Load() != 0 {
				result["drive_downloads"] = 1
				result["drive_file_downloads"] = 1
			}
			// Settings and the share screens tell the owner whether network-drive
			// shares stream over HTTPS or stop at a 4 GiB ZIP, and which port to
			// forward to lift that.
			if r.Op == "storage_get" || r.Op == "storage_set_limit" {
				result["https_download_port"] = s.downloadHTTPSPort()
				result["https_downloads"] = s.httpsDownloadsOffered()
			}
		}
		return result, err
	}
	// Every household drive is a catalog; a drive that predates it is
	// migrated in the background first.
	if err := s.ensureCatalog(u); err != nil {
		return nil, err
	}
	switch {
	case r.Op == "chat.delete" || r.Op == "chat.deletions":
		return s.chatDeletion(u, d, r)
	case r.Op == "pending_list" || r.Op == "pending_accept" || r.Op == "pending_reject":
		return s.pendingEntry(u, d, r)
	case r.Op == "share_create" || r.Op == "share_list" || r.Op == "share_status" || r.Op == "share_revoke":
		result, err := s.shareEntry(u, d, r)
		if result != nil {
			result["storage_area"] = area
		}
		return result, err
	case strings.HasPrefix(r.Op, "upload_"):
		return s.stagedUpload(u, d, area, r)
	case r.Op == "drive_download":
		return s.issueDriveDownload(u, d, area, r.Values)
	case !catalogOperation(r.Op):
		return nil, fmt.Errorf("operation %s is not available in household mode", r.Op)
	}
	if area != "files" && (r.Op == "ipfs_pin" || r.Op == "backup_copy_to_files") {
		return nil, errors.New("copy destination must be Files")
	}
	// Accepted uploads not yet in the catalog are readable where they land.
	if result, handled, err := s.stagedRead(u.ID, area, r.Op, r.Values); handled {
		if result != nil {
			result["storage_area"] = area
		}
		return result, err
	}
	if s.stagedMutationPending(u.ID, area, r) {
		return nil, errors.New("This backup is being prepared on your node. Try again shortly.")
	}
	owner, err := storageUser(u, area)
	if err != nil {
		return nil, err
	}
	values := clientValues(r.Values)
	if values["operation_id"] == "" {
		values["operation_id"] = r.Nonce
	}
	if len(values["operation_id"]) > 128 {
		return nil, errors.New("invalid operation ID")
	}
	if !catalogReadOperation(r.Op) {
		// Revocation and recovery take this gate to wait for in-flight writes.
		unlock := s.lockDrive(u.DriveMID)
		defer unlock()
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked or not enrolled")
		}
	}
	s.mu.Unlock()
	result, err := s.runtime.catalogEntry(owner, r.Op, values)
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if r.Op == "drive_list" && str(result, "next_cursor") == "" {
		s.includeStagedUploads(result, u.ID, area, r.Values)
	}
	if r.Op != "backup_copy_to_files" {
		result["storage_area"] = area
	}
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
	if !ok || t.Expires < now() || u == nil || t.Generation != u.ContentGeneration || u.State != "active" || !active(u.Devices[t.DeviceID]) {
		s.mu.Unlock()
		w.WriteHeader(403)
		return
	}
	owner, scopeErr := storageUser(u, t.Area)
	s.mu.Unlock()
	if scopeErr != nil {
		w.WriteHeader(403)
		return
	}
	info, err := s.readStoredFile(owner, t.UserID, t.Area, "file_get_info", map[string]string{"path": t.Path, "content_id": t.CID})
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
		part, e := s.readStoredFile(owner, t.UserID, t.Area, "file_read", map[string]string{"path": t.Path, "content_id": t.CID, "start": fmt.Sprint(offset), "count": fmt.Sprint(count)})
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
