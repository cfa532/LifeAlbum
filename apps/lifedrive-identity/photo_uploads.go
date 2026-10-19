package main

import (
	"bytes"
	"crypto/hmac"
	"crypto/sha256"
	"crypto/tls"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"

	"golang.org/x/crypto/acme/autocert"
)

// PhotoKit sends original asset bodies, not our encrypted RPC envelopes. This
// separate listener only serves TLS and never exposes the identity/RPC routes.
// Its certificate must be trusted by iOS; certificates and keys stay node-local.
func (s *service) startPhotoUploadServer() (*http.Server, error) {
	if s.cfg.PhotoUploadURL == "" && s.cfg.PhotoUploadListen == "" && s.cfg.PhotoUploadTLSMode == "" && s.cfg.PhotoUploadTLSCert == "" && s.cfg.PhotoUploadTLSKey == "" {
		return nil, nil
	}
	origin, err := photoUploadOrigin(s.cfg.PhotoUploadURL, s.cfg.PhotoUploadListen)
	if err != nil {
		return nil, err
	}
	mode := s.cfg.PhotoUploadTLSMode
	if mode == "" && s.cfg.PhotoUploadTLSCert != "" && s.cfg.PhotoUploadTLSKey != "" {
		mode = "pem" // Existing configurations predate the explicit mode field.
	}
	var tlsConfig *tls.Config
	switch mode {
	case "acme":
		if !s.cfg.PhotoUploadACMETOS {
			return nil, errors.New("automatic photo HTTPS terms were not accepted")
		}
		host, err := photoACMEHostname(origin)
		if err != nil {
			return nil, err
		}
		cacheRoot := filepath.Join(s.cfg.StateDir, "photo-acme")
		// Isolate each configured hostname. autocert may serve a cached
		// certificate before consulting HostPolicy, so a shared cache could keep
		// an old hostname live after an operator changes domains.
		cacheDirectory := filepath.Join(cacheRoot, digest(host))
		if err := os.MkdirAll(cacheDirectory, 0700); err != nil {
			return nil, fmt.Errorf("photo ACME cache: %w", err)
		}
		if err := os.Chmod(cacheRoot, 0700); err != nil {
			return nil, fmt.Errorf("photo ACME cache permissions: %w", err)
		}
		if err := os.Chmod(cacheDirectory, 0700); err != nil {
			return nil, fmt.Errorf("photo ACME cache permissions: %w", err)
		}
		manager := &autocert.Manager{
			Prompt:     autocert.AcceptTOS,
			Cache:      autocert.DirCache(cacheDirectory),
			HostPolicy: autocert.HostWhitelist(host),
		}
		tlsConfig = manager.TLSConfig()
		// TLS-ALPN-01 validators may negotiate TLS 1.2. Photo clients still use
		// publicly trusted HTTPS and modern cipher suites from Go's TLS stack.
		tlsConfig.MinVersion = tls.VersionTLS12
	case "pem":
		if _, err := photoUploadCertificate(s.cfg, origin); err != nil {
			return nil, err
		}
		tlsConfig = &tls.Config{MinVersion: tls.VersionTLS13,
			// Renewal replaces node-local files. Load the current pair on each
			// handshake so renewal never requires restarting users' transfers.
			GetCertificate: func(*tls.ClientHelloInfo) (*tls.Certificate, error) {
				return photoUploadCertificate(s.cfg, origin)
			}}
	default:
		return nil, errors.New("unknown photo upload TLS mode")
	}
	directory := filepath.Join(s.cfg.StateDir, "photo-incoming")
	entries, err := os.ReadDir(directory)
	if err != nil && !errors.Is(err, os.ErrNotExist) {
		return nil, err
	}
	for _, entry := range entries {
		if !entry.IsDir() && strings.HasPrefix(entry.Name(), "asset-") {
			if err := os.Remove(filepath.Join(directory, entry.Name())); err != nil {
				return nil, err
			}
		}
	}
	listener, err := net.Listen("tcp", s.cfg.PhotoUploadListen)
	if err != nil {
		return nil, err
	}
	server := &http.Server{Handler: http.HandlerFunc(s.photoUpload), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second,
		MaxHeaderBytes: 16384, TLSConfig: tlsConfig}
	s.mu.Lock()
	s.photoReady = true
	s.mu.Unlock()
	go func() {
		defer func() { s.mu.Lock(); s.photoReady = false; s.mu.Unlock() }()
		if err := server.Serve(tls.NewListener(listener, server.TLSConfig)); err != nil && !errors.Is(err, http.ErrServerClosed) {
			log.Printf("Photo upload listener stopped: %v", err)
		}
	}()
	return server, nil
}

type photoUploadPermit struct {
	ID, UserID, DeviceID, Epoch, Root, Stem, Extension, SourceTag, Month string
	Generation                                                           uint64
	Expires                                                              int64
}

func photoHex(value string, count int) bool {
	if len(value) != count {
		return false
	}
	for _, c := range value {
		if !strings.ContainsRune("0123456789abcdef", c) {
			return false
		}
	}
	return true
}

// Called only behind the existing signed, device-authenticated RPC boundary.
func (s *service) photoBackupOperation(u *user, d *device, r request) (any, error) {
	v := r.Values
	if r.Op == "photos.configure" {
		if v["enabled"] != "1" {
			d.PhotoBackupEpoch = ""
			return map[string]any{"enabled": false}, s.save()
		}
		if !s.photoReady {
			return nil, errors.New("photo uploads need a direct HTTPS endpoint on this node")
		}
		if v["content_generation"] != fmt.Sprint(u.ContentGeneration) {
			return nil, errors.New("content generation changed")
		}
		if !photoHex(v["epoch"], 64) {
			return nil, errors.New("invalid photo backup scope")
		}
		if u.ContentResetMode == "empty" && d.BackupResumeGeneration != u.ContentGeneration {
			return nil, errors.New("backups paused after reset")
		}
		if d.SyncRoot == "" {
			return nil, errors.New("set this device's backup folder first")
		}
		d.PhotoBackupEpoch = v["epoch"]
		return map[string]any{"enabled": true, "upload_origin": strings.TrimRight(s.cfg.PhotoUploadURL, "/")}, s.save()
	}
	if d.PhotoBackupEpoch == "" || v["epoch"] != d.PhotoBackupEpoch || v["content_generation"] != fmt.Sprint(u.ContentGeneration) {
		return nil, errors.New("photo backup consent or generation changed")
	}
	if u.ContentResetMode == "empty" && d.BackupResumeGeneration != u.ContentGeneration {
		return nil, errors.New("backups paused after reset")
	}
	if r.Op == "photos.status" {
		return map[string]any{"enabled": true}, nil
	}
	if !photoHex(v["resource"], 64) {
		return nil, errors.New("invalid photo resource")
	}
	id := digest(strings.Join([]string{"photos/v1", u.ID, d.ID, fmt.Sprint(u.ContentGeneration), v["resource"]}, ":"))
	if r.Op == "photos.receipt" {
		return s.photoReceipt(u, d, id)
	}
	stem, ext, month := v["stem"], v["extension"], v["month"]
	if stem == "" || cleanName(stem) != stem || len(stem) > 120 || !photoHex(v["source_tag"], 12) || len(ext) > 16 {
		return nil, errors.New("invalid photo name")
	}
	for _, c := range ext {
		if !strings.ContainsRune("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789", c) {
			return nil, errors.New("invalid photo extension")
		}
	}
	if month != "" {
		if _, err := time.Parse("/2006/01", month); err != nil {
			return nil, errors.New("invalid photo month")
		}
	}
	permit := photoUploadPermit{ID: id, UserID: u.ID, DeviceID: d.ID, Epoch: d.PhotoBackupEpoch, Root: d.SyncRoot,
		Stem: stem, Extension: ext, SourceTag: v["source_tag"], Month: month, Generation: u.ContentGeneration, Expires: now() + 24*60*60}
	encoded, err := json.Marshal(permit)
	if err != nil {
		return nil, err
	}
	mac := hmac.New(sha256.New, s.tunnelKey.Bytes())
	mac.Write([]byte("lifedrive-photo-upload/v1\n"))
	mac.Write(encoded)
	token := base64.RawURLEncoding.EncodeToString(encoded) + "." + base64.RawURLEncoding.EncodeToString(mac.Sum(nil))
	return map[string]any{"upload_id": id, "url": strings.TrimRight(s.cfg.PhotoUploadURL, "/") + "/v1/photo-upload/" + id,
		"token": token, "expires_at": permit.Expires}, nil
}

func (s *service) photoReceipt(u *user, d *device, id string) (map[string]any, error) {
	if a, ok := s.uploads[id]; ok && a.UserID == u.ID && a.DeviceID == d.ID && a.ContentGeneration == u.ContentGeneration && a.Accepted && a.Failed == "" {
		return stagedCompletionReply(id, a), nil
	}
	return s.catalogUploadReceipt(u, d.ID, id)
}

// s.mu must be held. Check again after receiving the bytes: revocation, reset,
// consent changes and a moved device root invalidate already-issued permits.
func (s *service) photoOwner(p photoUploadPermit) (*user, *device, error) {
	u := s.state.Users[p.UserID]
	if s.fatal || u == nil || u.State != "active" || u.ContentGeneration != p.Generation {
		return nil, nil, errors.New("photo upload access changed")
	}
	d := u.Devices[p.DeviceID]
	if !active(d) || d.PhotoBackupEpoch != p.Epoch || p.Epoch == "" || d.SyncRoot != p.Root ||
		(u.ContentResetMode == "empty" && d.BackupResumeGeneration != u.ContentGeneration) {
		return nil, nil, errors.New("photo upload access changed")
	}
	return u, d, nil
}

func (s *service) photoUpload(w http.ResponseWriter, r *http.Request) {
	if strings.HasPrefix(r.URL.Path, "/v1/network-download/") {
		s.networkDownloadHTTP(w, r)
		return
	}
	w.Header().Set("Cache-Control", "no-store")
	w.Header().Set("X-Content-Type-Options", "nosniff")
	if r.TLS == nil {
		http.NotFound(w, r)
		return
	}
	if r.URL.Path == "/v1/photo-control" {
		if r.Method != "POST" {
			w.WriteHeader(http.StatusMethodNotAllowed)
			return
		}
		if err := http.NewResponseController(w).SetReadDeadline(time.Now().Add(30 * time.Second)); err != nil {
			w.WriteHeader(http.StatusServiceUnavailable)
			return
		}
		raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 16384))
		var req request
		if err != nil || json.Unmarshal(raw, &req) != nil || (req.Op != "photos.prepare" && req.Op != "photos.receipt" && req.Op != "photos.status") {
			w.WriteHeader(http.StatusBadRequest)
			return
		}
		// Reuse the signed-request verifier, nonce journal and device checks.
		// This listener deliberately cannot enroll devices or change consent.
		r.Body = io.NopCloser(bytes.NewReader(raw))
		s.handle(w, r)
		return
	}
	if !strings.HasPrefix(r.URL.Path, "/v1/photo-upload/") {
		http.NotFound(w, r)
		return
	}
	if r.Method == "OPTIONS" {
		w.WriteHeader(http.StatusNotImplemented)
		return
	} // Complete-body uploads; no unsupported resumability promise.
	if r.Method != "POST" {
		w.WriteHeader(http.StatusMethodNotAllowed)
		return
	}
	// The signed token is only an upload capability, never a user/device key.
	token := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	parts := strings.Split(token, ".")
	if len(token) > 8192 || len(parts) != 2 {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	raw, err := base64.RawURLEncoding.DecodeString(parts[0])
	if err != nil {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	signature, err := base64.RawURLEncoding.DecodeString(parts[1])
	if err != nil {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	mac := hmac.New(sha256.New, s.tunnelKey.Bytes())
	mac.Write([]byte("lifedrive-photo-upload/v1\n"))
	mac.Write(raw)
	var permit photoUploadPermit
	if !hmac.Equal(signature, mac.Sum(nil)) || json.Unmarshal(raw, &permit) != nil || permit.Expires < now() ||
		!photoHex(permit.ID, 64) || r.URL.Path != "/v1/photo-upload/"+permit.ID {
		w.WriteHeader(http.StatusUnauthorized)
		return
	}
	s.mu.Lock()
	u, d, err := s.photoOwner(permit)
	if err != nil {
		s.mu.Unlock()
		w.WriteHeader(http.StatusForbidden)
		return
	}
	if _, err := s.photoReceipt(u, d, permit.ID); err == nil {
		_, _, ownerErr := s.photoOwner(permit)
		s.mu.Unlock()
		if ownerErr != nil {
			w.WriteHeader(http.StatusForbidden)
		} else {
			w.WriteHeader(http.StatusCreated)
		}
		return
	}
	if _, _, err = s.photoOwner(permit); err != nil {
		s.mu.Unlock()
		w.WriteHeader(http.StatusForbidden)
		return
	}
	if _, exists := s.uploads[permit.ID]; exists {
		s.mu.Unlock()
		w.WriteHeader(http.StatusConflict)
		return
	}
	queued := 0
	for _, a := range s.uploads {
		if a.Local && a.Accepted && !a.Complete {
			queued++
		}
	}
	if queued >= maxItems {
		s.mu.Unlock()
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	if s.uploadBusy == nil {
		s.uploadBusy = map[string]bool{}
	}
	if s.uploadBusy[permit.ID] || s.activeUploadCount()+s.uploadAdmissions >= 64 {
		s.mu.Unlock()
		w.WriteHeader(http.StatusServiceUnavailable)
		return
	}
	s.uploadBusy[permit.ID] = true
	s.uploadAdmissions++
	s.mu.Unlock()
	defer func() { s.mu.Lock(); delete(s.uploadBusy, permit.ID); s.uploadAdmissions--; s.mu.Unlock() }()
	// Bound each request independently without holding the global identity lock
	// while a large video travels over a slow connection.
	controller := http.NewResponseController(w)
	_ = controller.SetReadDeadline(time.Now().Add(30 * time.Minute))
	_ = controller.SetWriteDeadline(time.Now().Add(30 * time.Minute))
	const maximum = int64(64 << 30)
	if r.ContentLength > maximum {
		w.WriteHeader(http.StatusRequestEntityTooLarge)
		return
	}
	directory := filepath.Join(s.cfg.StateDir, "photo-incoming")
	if err := os.MkdirAll(directory, 0700); err != nil {
		w.WriteHeader(500)
		return
	}
	f, err := os.CreateTemp(directory, "asset-")
	if err != nil {
		w.WriteHeader(500)
		return
	}
	defer os.Remove(f.Name())
	hash := sha256.New()
	size, err := io.Copy(io.MultiWriter(f, hash), http.MaxBytesReader(w, r.Body, maximum))
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil || (r.ContentLength >= 0 && size != r.ContentLength) {
		w.WriteHeader(http.StatusBadRequest)
		return
	}
	name := permit.Stem + "--" + permit.SourceTag + "-" + hex.EncodeToString(hash.Sum(nil))
	if permit.Extension != "" {
		name += "." + permit.Extension
	}
	target := permit.Root + "/Photos" + permit.Month + "/" + name
	s.mu.Lock()
	defer s.mu.Unlock()
	u, _, err = s.photoOwner(permit)
	if err != nil {
		w.WriteHeader(http.StatusForbidden)
		return
	}
	path := s.runtime.stagedPath(permit.ID)
	if err = os.MkdirAll(filepath.Dir(path), 0700); err == nil {
		err = os.Rename(f.Name(), path)
	}
	if err == nil {
		var dir *os.File
		dir, err = os.Open(filepath.Dir(path))
		if err == nil {
			err = dir.Sync()
			_ = dir.Close()
		}
	}
	if err != nil {
		w.WriteHeader(500)
		return
	}
	a := upload{UploadToken: permit.ID, UserID: permit.UserID, DeviceID: permit.DeviceID, Area: "backups", Target: target,
		ContentGeneration: permit.Generation, Local: true, Size: size, Offset: size, Expires: now() + uploadIdleSeconds("backups")}
	if err = s.acceptStagedUpload(permit.ID, &a, nil); err != nil {
		w.WriteHeader(500)
		return
	}
	s.uploads[permit.ID] = a
	if err = s.saveUploads(); err != nil {
		w.WriteHeader(500)
		return
	}
	s.wakeCommits()
	w.Header().Set("X-LifeDrive-Upload-ID", permit.ID)
	w.WriteHeader(http.StatusCreated)
}
