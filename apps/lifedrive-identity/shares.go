package main

import (
	"crypto/subtle"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"log"
	"sort"
	"strconv"
	"strings"
	"time"
)

// Only the private identity journal holds ownership, password digests and
// viewer receipts. Public responses expose an isolated snapshot or a read-only
// live capability; network roots and credentials never leave this journal.
type managedShare struct {
	NetworkDrive   string          `json:"network_drive,omitempty"`
	NetworkBinding string          `json:"network_binding,omitempty"`
	Token          string          `json:"token"`
	UserID         string          `json:"user_id"`
	Area           string          `json:"storage_area"`
	Path           string          `json:"path"`
	Kind           string          `json:"kind"`
	CreatedAt      string          `json:"created_at"`
	ExpiresAt      string          `json:"expires_at"`
	MaxViewers     int             `json:"max_viewers"`
	PasswordHash   string          `json:"password_hash,omitempty"`
	Viewers        map[string]bool `json:"viewers,omitempty"`
	MID            string          `json:"mid,omitempty"`
	Version        string          `json:"version,omitempty"`
	CID            string          `json:"cid,omitempty"`
	Revoked        bool            `json:"revoked,omitempty"`
	// An upload link (Kind "upload") publishes nothing: Path is the Files folder
	// that kept deliveries go to, MaxBytes limits each file, and Uploads counts
	// files that landed against MaxViewers.
	MaxBytes int64 `json:"max_bytes,omitempty"`
	Uploads  int   `json:"uploads,omitempty"`
	// AutoApprove keeps each delivery in Path as it arrives instead of holding it for
	// the owner's decision. The owner chose it for this link when creating it.
	AutoApprove bool `json:"auto_approve,omitempty"`
}

func shareToken(value string) bool {
	if len(value) < 22 || len(value) > 64 {
		return false
	}
	for _, c := range value {
		if !(c >= 'a' && c <= 'z' || c >= 'A' && c <= 'Z' || c >= '0' && c <= '9' || c == '-' || c == '_') {
			return false
		}
	}
	return true
}
func shareDigest(value string) bool {
	decoded, err := hex.DecodeString(value)
	return err == nil && len(decoded) == 32 && value == strings.ToLower(value)
}

// A file or folder share may never expire (empty ExpiresAt) and may have no
// viewer limit (MaxViewers 0), at its owner's choice. An upload link, a write
// path open to anyone holding it, always has both (shareTerms).
func (r *managedShare) expired() bool {
	if r.ExpiresAt == "" {
		return false
	}
	expiry, err := time.Parse(time.RFC3339, r.ExpiresAt)
	return err != nil || !time.Now().Before(expiry)
}
func (r *managedShare) unlimited() bool { return r.MaxViewers == 0 }

// The expiry and viewer limit of a new share, as stored: an empty expires_at
// and a max_viewers of 0 mean none, for file and folder shares only.
func shareTerms(values map[string]string, kind string) (string, int, error) {
	expiresAt := ""
	if values["expires_at"] != "" || kind == "upload" {
		expires, err := time.Parse(time.RFC3339, values["expires_at"])
		if err != nil || !expires.After(time.Now()) {
			return "", 0, errors.New("lifedrive.share.invalid_expiry")
		}
		expiresAt = expires.UTC().Format(time.RFC3339)
	}
	minimum := 0
	if kind == "upload" {
		minimum = 1
	}
	limit, err := strconv.Atoi(values["max_viewers"])
	if err != nil || limit < minimum || limit > 10000 {
		return "", 0, errors.New("lifedrive.share.invalid_limit")
	}
	return expiresAt, limit, nil
}
func (r *managedShare) view() map[string]any {
	source := "files"
	if r.NetworkDrive != "" {
		source = "network"
	}
	used := len(r.Viewers)
	if r.Kind == "upload" {
		used = r.Uploads
	}
	return map[string]any{"token": r.Token, "path": r.Path, "kind": r.Kind,
		"created_at": r.CreatedAt, "expires_at": r.ExpiresAt, "max_viewers": r.MaxViewers,
		"viewers_used": used, "password_protected": r.PasswordHash != "",
		"source": source, "max_bytes": r.MaxBytes, "auto_approve": r.AutoApprove, "exhausted": !r.unlimited() && used >= r.MaxViewers}
}

// Called with s.mu held. The drive gate protects publication against file
// mutations and concurrent share operations; Leither calls release s.mu.
func (s *service) shareEntry(u *user, d *device, request request) (map[string]any, error) {
	if request.Op == "share_status" {
		area, err := storageArea(request.Values["storage_area"])
		if err != nil {
			return nil, err
		}
		return s.shareCreationStatus(u, area, request.Values["token"])
	}
	if request.Op == "share_create" && request.Values["async"] == "1" && request.Values["kind"] != "upload" {
		return s.beginShareCreation(u, d, request)
	}
	// Listing reads only the share journal under mu. Waiting for the drive
	// gate here also stalls public requests queued behind this MApp call.
	if request.Op != "share_list" {
		lockWait := sharePhase(request.Op, "lock_wait")
		unlock := s.lockDrive(u.DriveMID)
		lockWait()
		defer unlock()
		defer sharePhase(request.Op, "total_after_lock")()
	}
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked or not enrolled")
	}
	if request.Op == "share_list" {
		records := []*managedShare{}
		for _, r := range s.state.Shares {
			if r.UserID == u.ID && !r.Revoked && !r.expired() && (r.CID != "" || r.Kind == "upload" || s.networkShareConnected(r)) {
				records = append(records, r)
			}
		}
		sort.Slice(records, func(i, j int) bool { return records[i].CreatedAt > records[j].CreatedAt })
		views := []map[string]any{}
		for _, r := range records {
			view := r.view()
			if n := s.state.NetworkDrives[r.NetworkDrive]; n != nil {
				view["network_name"] = n.Name
			}
			views = append(views, view)
		}
		return map[string]any{"shares": views}, nil
	}
	if s.state.Shares == nil {
		s.state.Shares = map[string]*managedShare{}
	}
	token := request.Values["token"]
	if !shareToken(token) {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	if request.Op == "share_revoke" {
		record := s.state.Shares[token]
		if record == nil || record.UserID != u.ID {
			return nil, errors.New("lifedrive.share.not_found")
		}
		// Deny resolution durably before deleting published content. Failed
		// deletion remains in the journal for the cleanup worker to retry.
		record.Revoked = true
		if err := s.save(); err != nil {
			return nil, err
		}
		if err := s.removeShare(u, record); err != nil {
			return nil, err
		}
		return map[string]any{"token": token, "revoked": true}, nil
	}
	values := request.Values
	area, err := storageArea(values["storage_area"])
	if err != nil {
		return nil, err
	}
	owner, err := storageUser(u, area)
	if err != nil {
		return nil, err
	}
	kind := values["kind"]
	if kind != "file" && kind != "folder" && kind != "upload" {
		return nil, errors.New("lifedrive.share.invalid_kind")
	}
	// An upload link names the folder deliveries go to, which may be the root.
	var path string
	if kind == "upload" {
		path, err = normalizeDirectory(values["path"])
	} else {
		path, err = normalizeObjectPath(values["path"])
	}
	if err != nil || kind == "upload" && area != "files" {
		return nil, errors.New("lifedrive.share.invalid_path")
	}
	// A selection becomes an isolated folder snapshot, never the parent folder.
	var paths []string
	if raw := values["paths"]; raw != "" {
		if kind != "folder" || json.Unmarshal([]byte(raw), &paths) != nil || len(paths) < 2 || len(paths) > 10000 {
			return nil, errors.New("lifedrive.share.invalid_path")
		}
		names := map[string]bool{}
		for i, selected := range paths {
			clean, cleanErr := normalizeObjectPath(selected)
			if cleanErr != nil || names[baseName(clean)] {
				return nil, errors.New("lifedrive.share.invalid_path")
			}
			names[baseName(clean)] = true
			paths[i] = clean
			if s.stagedMutationPending(u.ID, area, requestWithSharePath(request, clean)) {
				return nil, errors.New("This file is still being prepared on your node. Try sharing it shortly.")
			}
		}
		path = "/Shared files"
	}
	if s.stagedMutationPending(u.ID, area, request) {
		return nil, errors.New("This backup is still being prepared on your node. Try sharing it shortly.")
	}
	expiresAt, limit, err := shareTerms(values, kind)
	if err != nil {
		return nil, err
	}
	password := values["password_hash"]
	if password != "" && !shareDigest(password) {
		return nil, errors.New("lifedrive.share.invalid_password")
	}
	// An upload link is a write path, so it never exists without a password,
	// and each file has a size limit.
	maxBytes := int64(0)
	if kind == "upload" {
		if password == "" {
			return nil, errors.New("lifedrive.share.password_required")
		}
		if maxBytes = parseInt64(values["max_bytes"], 0); maxBytes < 1 || maxBytes > maxUploadLinkBytes {
			return nil, errors.New("lifedrive.share.invalid_size_limit")
		}
		s.mu.Unlock()
		exists := s.runtime.folderExists(owner, path)
		s.mu.Lock()
		if !exists {
			return nil, errors.New("lifedrive.share.invalid_path")
		}
		if s.fatal || u.State != "active" || !active(d) {
			return nil, errors.New("device access revoked or not enrolled")
		}
	}
	if _, exists := s.state.Shares[token]; exists {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	count := 0
	for _, r := range s.state.Shares {
		if r.UserID == u.ID {
			count++
		}
	}
	if count >= 500 {
		return nil, errors.New("lifedrive.share.too_many")
	}
	record := &managedShare{Token: token, UserID: u.ID, Area: area, Path: path, Kind: kind,
		CreatedAt: time.Now().UTC().Format(time.RFC3339), ExpiresAt: expiresAt,
		MaxViewers: limit, PasswordHash: password, Viewers: map[string]bool{}, MaxBytes: maxBytes,
		AutoApprove: kind == "upload" && values["auto_approve"] == "1"}
	// Reserve before publication so an interrupted request can be cleaned up.
	s.state.Shares[token] = record
	if err := s.save(); err != nil {
		return nil, err
	}
	if kind == "upload" {
		return map[string]any{"share": record.view()}, nil
	}
	snapshot := *record
	s.mu.Unlock()
	var mid, version, cid string
	var source string
	var folder bool
	var cleanup func()
	if len(paths) > 0 {
		source, cleanup, err = s.runtime.selectionSnapshot(owner, paths)
		folder = true
	} else {
		source, folder, cleanup, err = s.runtime.catalogSnapshot(owner, path)
	}
	if err == nil && folder != (kind == "folder") {
		err = errors.New("lifedrive.share.invalid_kind")
	}
	if err == nil {
		mid, version, cid, err = s.runtime.publishManagedShare(owner, snapshot, source)
	}
	cleanup()
	s.mu.Lock()
	record.MID, record.Version, record.CID = mid, version, cid
	if err != nil || s.fatal || u.State != "active" || !active(d) {
		record.Revoked = true
		if saveErr := s.save(); saveErr != nil {
			return nil, saveErr
		}
		if err == nil {
			err = errors.New("device access revoked or not enrolled")
		}
		return nil, err
	}
	if err := s.save(); err != nil {
		return nil, err
	}
	return map[string]any{"share": record.view()}, nil
}

func shareStage(r managedShare) string { return "/lifedrive-shares/" + r.Token }

// Every phase is logged, not only slow ones: this measures where share creation
// spends its time. Like uploadPhase, it carries no names, tokens or identities.
func sharePhase(op, name string) func() {
	started := time.Now()
	return func() {
		log.Printf("LifeDrive share op=%s phase=%s duration_ms=%d", op, name, time.Since(started).Milliseconds())
	}
}

// Same isolated File MiMei layout as the web server's publishShare. Only the
// selected committed file/folder is copied; never the user's drive container.
// Publishes an isolated copy of sourceCID, the selected file or a snapshot of
// the selected folder (catalogSnapshot). The caller checked its kind.
func (rt *runtime) publishManagedShare(u *user, r managedShare, sourceCID string) (mid, version, cid string, err error) {
	done := sharePhase("publish", "login")
	sid, err := rt.login(u)
	done()
	if err != nil {
		return "", "", "", err
	}
	source := "ipfs/" + sourceCID
	done = sharePhase("publish", "source_stat")
	stat, err := rt.rpc.FilesStat(sid, source)
	done()
	if err != nil || !validSharedCID(statHash(stat)) {
		return "", "", "", errors.New("lifedrive.share.invalid_path")
	}
	// This right is the existing web share's public read policy, applied only
	// to this explicitly published copy. Private drive rights are untouched.
	done = sharePhase("publish", "mm_create")
	mid, err = rt.rpc.MMCreate(sid, rt.cfg.AppID, "lifedrive.share-content/v1", r.Token, byte(1), uint64(0x07276704))
	done()
	if err != nil {
		return mid, "", "", err
	}
	stage := shareStage(r)
	done = sharePhase("publish", "stage_mkdir")
	err = rt.ensureShareDirectory(sid, stage)
	done()
	if err != nil {
		return mid, "", "", fmt.Errorf("lifedrive.share.stage_failed: %w", err)
	}
	defer func() { _ = rt.removeContentTree(sid, stage) }()
	done = sharePhase("publish", "copy")
	err = rt.copyShareContent(sourceCID, stage+"/"+baseName(r.Path))
	done()
	if err != nil {
		return mid, "", "", err
	}
	done = sharePhase("publish", "flush")
	tree, err := rt.flushShareDirectory(sid, stage)
	done()
	if err != nil {
		return mid, "", "", err
	}
	done = sharePhase("publish", "set_cid")
	version, err = rt.rpc.MFSetCid(sid, mid, tree)
	done()
	if err != nil {
		return mid, version, "", err
	}
	done = sharePhase("publish", "verify")
	published, err := rt.rpc.FilesStat("", mimeiURL(mid, "last", "/"+baseName(r.Path)))
	done()
	if err != nil || statHash(published) != statHash(stat) {
		return mid, version, "", errors.New("Could not verify the published share.")
	}
	return mid, version, statHash(stat), nil
}

// Public resolution does not call RunMApp or read the private drive. Password
// and expiry checks precede the viewer receipt, and receipts survive restarts.
func (s *service) openManagedShare(token, viewer, password string) (map[string]any, error) {
	if s.fatal {
		return nil, errors.New("share storage unavailable")
	}
	if !shareToken(token) || !shareToken(viewer) || password != "" && !shareDigest(password) {
		return nil, errors.New("lifedrive.share.invalid_token")
	}
	r := s.state.Shares[token]
	if r == nil || r.Revoked || (r.CID == "" && r.Kind != "upload" && r.NetworkDrive == "") {
		return nil, errors.New("lifedrive.share.not_found")
	}
	if r.NetworkDrive != "" && !s.networkShareConnected(r) {
		return nil, errors.New("lifedrive.share.not_found")
	}
	owner := s.state.Users[r.UserID]
	if owner == nil || owner.State != "active" {
		return nil, errors.New("lifedrive.share.not_found")
	}
	if r.expired() {
		return nil, errors.New("lifedrive.share.expired")
	}
	// The limit is checked before the password, so a visitor holding a used-up
	// link is told so rather than asked for a password that cannot help. A
	// viewer who already opened the link is not counted again.
	receipt := digest(viewer)
	if r.Kind == "upload" {
		if r.PasswordHash == "" {
			return nil, errors.New("lifedrive.share.not_found")
		}
		// Allow authenticated visitors to reconcile a completed batch even at
		// its limit. The upload begin/complete paths still enforce the quota.
	} else if !r.unlimited() && !r.Viewers[receipt] && len(r.Viewers) >= r.MaxViewers {
		return nil, errors.New("lifedrive.share.exhausted")
	}
	if r.PasswordHash != "" {
		if password == "" {
			return nil, errors.New("lifedrive.share.password_required")
		}
		if subtle.ConstantTimeCompare([]byte(password), []byte(r.PasswordHash)) != 1 {
			return nil, errors.New("lifedrive.share.password_invalid")
		}
	}
	// An upload link names no file and counts deliveries rather than opens, so
	// opening it records nothing. The visitor gets the form and the limits.
	if r.Kind == "upload" {
		name := baseName(r.Path)
		if name == "" {
			name = "Home"
		}
		view := r.view()
		view["path"] = "/" + baseName(r.Path)
		return map[string]any{"share": view, "share_mid": "", "name": name, "content_id": ""}, nil
	}
	if r.Viewers == nil {
		r.Viewers = map[string]bool{}
	}
	// An unlimited share records no viewers: nothing is counted against it, and
	// its state would otherwise grow with every browser that opens it.
	if !r.unlimited() && !r.Viewers[receipt] {
		r.Viewers[receipt] = true
		if err := s.save(); err != nil {
			return nil, err
		}
	}
	view := r.view()
	view["path"] = "/" + baseName(r.Path)
	name := baseName(r.Path)
	if r.NetworkDrive != "" && name == "" {
		name = "Shared folder"
	}
	return map[string]any{"share": view, "share_mid": r.MID, "name": name, "content_id": r.CID}, nil
}

// s.mu and the owner's drive gate are held by the caller. Repeatable cleanup
// also handles interrupted publication using the token's deterministic MiMei.
func (s *service) removeShare(u *user, r *managedShare) error {
	// An upload link published no copy. Its deliveries stay waiting for the
	// owner, who then names the folder they go to.
	if r.Kind != "upload" && r.NetworkDrive == "" {
		owner, err := storageUser(u, r.Area)
		if err != nil {
			return err
		}
		snapshot := *r
		s.mu.Unlock()
		err = s.runtime.removeManagedShare(owner, snapshot)
		s.mu.Lock()
		if err != nil {
			return fmt.Errorf("The link is disabled, but published-copy cleanup will retry: %w", err)
		}
	}
	delete(s.state.Shares, r.Token)
	return s.save()
}
func (rt *runtime) removeManagedShare(u *user, r managedShare) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	mid := r.MID
	if mid == "" {
		mid, err = rt.rpc.MMCreate(sid, rt.cfg.AppID, "lifedrive.share-content/v1", r.Token, byte(1), uint64(0x07276704))
		if err != nil {
			return err
		}
	}
	// Delete all versions of the single-use share container, including an
	// ambiguous MFSetCid result interrupted before its version was journaled.
	// A container Leither no longer has ("30000:No MiMei mid[...]") is already
	// removed: cleanup is retried until every target is gone (content reset).
	if _, err = rt.rpc.MMDelVers(sid, mid); err != nil && !strings.Contains(err.Error(), "No MiMei mid[") {
		return err
	}
	if err := rt.removeContentTree(sid, shareStage(r)); err != nil {
		return err
	}
	return nil
}
func (s *service) expireShares() {
	for {
		s.mu.Lock()
		tokens := []string{}
		for token, r := range s.state.Shares {
			if r.Revoked || r.expired() || (r.CID == "" && r.Kind != "upload" && r.NetworkDrive == "") {
				tokens = append(tokens, token)
			}
		}
		for _, token := range tokens {
			r := s.state.Shares[token]
			if s.fatal || r == nil {
				continue
			}
			u := s.state.Users[r.UserID]
			if u == nil {
				continue
			}
			unlock := s.lockDrive(u.DriveMID)
			r = s.state.Shares[token]
			if !s.fatal && r != nil && (r.Revoked || r.expired() || (r.CID == "" && r.Kind != "upload" && r.NetworkDrive == "")) {
				r.Revoked = true
				if s.save() == nil {
					_ = s.removeShare(u, r)
				}
			}
			unlock()
		}
		s.mu.Unlock()
		time.Sleep(time.Minute)
	}
}

// Copy the request values so each selected path gets the existing upload guard.
func requestWithSharePath(original request, path string) request {
	original.Values = map[string]string{"path": path}
	return original
}

func (rt *runtime) selectionSnapshot(u *user, paths []string) (string, func(), error) {
	cleanup := func() {}
	sid, err := rt.login(u)
	if err != nil {
		return "", cleanup, err
	}
	stage := "/lifedrive-unions/" + u.ID + "/" + randomID()
	cleanup = func() { _ = rt.removeContentTree(sid, stage) }
	if err = rt.ensureShareDirectory(sid, stage); err != nil {
		return "", cleanup, err
	}
	for _, path := range paths {
		cid, _, release, snapshotErr := rt.catalogSnapshot(u, path)
		if snapshotErr == nil {
			snapshotErr = rt.copyShareContent(cid, stage+"/"+baseName(path))
		}
		release()
		if snapshotErr != nil {
			return "", cleanup, snapshotErr
		}
	}
	cid, err := rt.flushShareDirectory(sid, stage)
	return cid, cleanup, err
}
