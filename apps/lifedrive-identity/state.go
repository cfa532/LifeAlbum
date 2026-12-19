package main

import (
	"bytes"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
	"time"
)

type device struct {
	PhotoBackupEpoch       string `json:"photo_backup_epoch,omitempty"`
	BackupResumeGeneration uint64 `json:"backup_resume_generation,omitempty"`
	ExpiresAt              int64  `json:"expires_at,omitempty"`
	ID                     string `json:"id"`
	PublicKey              string `json:"public_key"`
	Label                  string `json:"label"`
	Platform               string `json:"platform"`
	Manager                bool   `json:"manage_devices"`
	State                  string `json:"state"`
	AddedAt                int64  `json:"added_at"`
	LastSeen               int64  `json:"last_seen"`
	RevokedAt              int64  `json:"revoked_at,omitempty"`
	// The top-level backup folder this phone's auto sync writes to, reported by
	// the phone itself, so the Synced page can name the device behind a folder.
	SyncRoot string `json:"sync_root,omitempty"`
	// BackupMID is this device's own backup container, created on its first
	// queued backup; BackupVersions are the versions this service committed
	// to it, oldest first, for retention. See backup_containers.go.
	BackupMID      string   `json:"backup_mid,omitempty"`
	BackupVersions []string `json:"backup_versions,omitempty"`
}
type user struct {
	ChatDeletions     map[string]*chatDeletionPolicy `json:"chat_deletions,omitempty"`
	Review            bool                           `json:"review,omitempty"`
	CatalogMID        string                         `json:"catalog_mid,omitempty"`
	CatalogArea       string                         `json:"-"`
	ContentGeneration uint64                         `json:"content_generation,omitempty"`
	ContentResetMode  string                         `json:"content_reset_mode,omitempty"`
	ContentResetAt    int64                          `json:"content_reset_at,omitempty"`
	ID                string                         `json:"user_id"`
	Name              string                         `json:"display_name"`
	Bio               string                         `json:"bio"`
	// The profile picture: an IPFS CID pinned on this node, and its image type.
	AvatarCID       string `json:"avatar_cid,omitempty"`
	AvatarMediaType string `json:"avatar_media_type,omitempty"`
	AuthorityUID    string `json:"authority_uid"`
	// BackupMID is the shared backup container every device wrote to before
	// each device had its own; it stays readable as the legacy archive.
	BackupMID string `json:"backup_mid"`
	// RootMID references the user's containers so one synchronization carries
	// them together. See backup_containers.go.
	RootMID string `json:"root_mid,omitempty"`
	// RetiredBackupMIDs are backup containers of devices whose records were
	// forgotten. The backups belong to the user, not the device, so they stay
	// in the backups area.
	RetiredBackupMIDs []string           `json:"retired_backup_mids,omitempty"`
	DriveMID          string             `json:"drive_mid"`
	IdentityMID       string             `json:"identity_mid"`
	Admin             bool               `json:"administrator"`
	State             string             `json:"state"`
	Revision          uint64             `json:"revision"`
	Devices           map[string]*device `json:"devices"`
	// Conversions that failed after the node accepted them, kept until the
	// person dismisses the report in an app. See video_convert.go.
	ConvertFailures []convertFailure `json:"convert_failures,omitempty"`
}
type invitation struct {
	NodeRecovery bool   `json:"node_recovery,omitempty"`
	Review       bool   `json:"review,omitempty"`
	ID           string `json:"id"`
	Kind         string `json:"kind"`
	SecretHash   string `json:"secret_hash"`
	UserID       string `json:"user_id,omitempty"`
	Issuer       string `json:"issuer,omitempty"`
	Expires      int64  `json:"expires"`
	PublicKey    string `json:"public_key,omitempty"`
	Label        string `json:"label,omitempty"`
	Platform     string `json:"platform,omitempty"`
	DeviceID     string `json:"device_id,omitempty"`
	State        string `json:"state"`
}
type event struct {
	At     int64  `json:"at"`
	Actor  string `json:"actor"`
	Target string `json:"target"`
	Action string `json:"action"`
}
type state struct {
	NetworkDrives map[string]*networkDrive `json:"network_drives,omitempty"`
	Shares        map[string]*managedShare `json:"shares,omitempty"`
	// Upload-link transfers in progress, kept so a restart can release their
	// staging objects, and when each held delivery arrived, for its discard
	// after 30 days unkept. See link_uploads.go.
	LinkUploads    map[string]linkUpload    `json:"link_uploads,omitempty"`
	LinkBatches    map[string]*linkBatch    `json:"link_batches,omitempty"`
	Deliveries     map[string]*heldDelivery `json:"deliveries,omitempty"`
	RecoveryHashes map[string]string        `json:"recovery_hashes"`
	Version        int                      `json:"version"`
	NodeID         string                   `json:"node_id"`
	Users          map[string]*user         `json:"users"`
	Invitations    map[string]*invitation   `json:"invitations"`
	Nonces         map[string]int64         `json:"nonces"`
	Events         []event                  `json:"events"`
}

func randomID() string {
	b := make([]byte, 32)
	if _, err := rand.Read(b); err != nil {
		panic("system entropy unavailable")
	}
	return base64.RawURLEncoding.EncodeToString(b)
}
func digest(value string) string { b := sha256.Sum256([]byte(value)); return hex.EncodeToString(b[:]) }
func now() int64                 { return time.Now().Unix() }

const browserSessionIdleSeconds int64 = 7 * 24 * 60 * 60

// Called only for a successful authenticated request, after access checks.
// Expired or revoked devices must never be revived by a late response.
func refreshBrowserSession(d *device) {
	if d != nil && d.Platform == "browser" && active(d) {
		d.LastSeen = now()
		d.ExpiresAt = d.LastSeen + browserSessionIdleSeconds
	}
}

func active(d *device) bool {
	return d != nil && d.State == "active" && (d.ExpiresAt == 0 || d.ExpiresAt > now())
}
func mobile(d *device) bool { return d.Platform == "ios" || d.Platform == "android" }

// A fsynced replace is the local transaction boundary. The process holds the
// exclusive state lock for its entire lifetime; no other writer can race it.
func atomicJSON(path string, value any) error {
	data, err := json.MarshalIndent(value, "", "  ")
	if err != nil {
		return err
	}
	return atomicBytes(path, data)
}

// Every fsynced replace costs about 50 ms on an ordinary disk, so a journal
// that has not changed is not rewritten: a read pays for its own durability,
// not for restating what is already on disk.
func atomicBytes(path string, data []byte) error {
	f, err := os.CreateTemp(filepath.Dir(path), ".identity-*")
	if err != nil {
		return err
	}
	name := f.Name()
	defer os.Remove(name)
	if err = f.Chmod(0600); err == nil {
		_, err = f.Write(data)
	}
	if err == nil {
		err = f.Sync()
	}
	closeErr := f.Close()
	if err != nil {
		return err
	}
	if closeErr != nil {
		return closeErr
	}
	if err = replaceFile(name, path); err != nil {
		return err
	}
	return syncDirectory(filepath.Dir(path))
}
func loadState(path, node string) (*state, error) {
	s := &state{Version: 1, NodeID: node, Users: map[string]*user{}, Invitations: map[string]*invitation{}, Nonces: map[string]int64{}}
	b, err := os.ReadFile(path)
	if errors.Is(err, os.ErrNotExist) {
		return s, nil
	}
	if err != nil {
		return nil, err
	}
	if json.Unmarshal(b, s) != nil || (s.Version < 1 || s.Version > catalogStateVersion) || s.NodeID != node || s.Users == nil || s.Invitations == nil || s.Nonces == nil {
		return nil, errors.New("invalid identity state; restore protected state before starting")
	}
	for id, u := range s.Users {
		if u == nil || u.ID != id || u.Devices == nil {
			return nil, errors.New("invalid user state")
		}
	}
	for id, up := range s.LinkUploads {
		if up.SpoolDir != "" && (!shareToken(id) || !filepath.IsAbs(up.SpoolDir) || up.Scratch != "") {
			return nil, errors.New("invalid link upload staging state")
		}
	}
	for key, batch := range s.LinkBatches {
		if !shareDigest(key) || batch == nil || batch.UserID == "" || batch.CatalogMID == "" || len(batch.Files) == 0 {
			return nil, errors.New("invalid upload batch")
		}
		for id, job := range batch.Files {
			if job == nil || !shareToken(id) || job.Batch != key || !filepath.IsAbs(job.SpoolDir) || job.Size < 0 || job.Size != job.Offset || job.Scratch != "" {
				return nil, errors.New("invalid queued link upload")
			}
		}
	}
	for token, share := range s.Shares {
		if share == nil || token != share.Token || !shareToken(token) || s.Users[share.UserID] == nil {
			return nil, errors.New("invalid share state")
		}
		if share.NetworkDrive != "" {
			if _, err := networkPath(share.Path); err != nil || !networkComponent(share.NetworkDrive) || !shareDigest(share.NetworkBinding) || !oneOf(share.Kind, "file", "folder") || share.MaxViewers < 0 || share.MaxViewers > 10000 || (share.PasswordHash != "" && !shareDigest(share.PasswordHash)) || share.CID != "" || share.MID != "" {
				return nil, errors.New("invalid network share state")
			}
			if _, err := time.Parse(time.RFC3339, share.ExpiresAt); share.ExpiresAt != "" && err != nil {
				return nil, errors.New("invalid network share expiry")
			}
			continue
		}
		if _, err := storageArea(share.Area); err != nil {
			return nil, errors.New("invalid share storage area")
		}
		// An upload link names the folder deliveries go to, which may be the
		// root, so its path is a directory; it always has a password and a
		// per-file size limit, and publishes nothing. See link_uploads.go.
		if share.Kind == "upload" {
			if _, err := normalizeDirectory(share.Path); err != nil || share.Area != "files" {
				return nil, errors.New("invalid share path")
			}
			if share.MaxViewers < 1 || share.MaxViewers > 10000 || !shareDigest(share.PasswordHash) ||
				share.MaxBytes < 1 || share.MaxBytes > maxUploadLinkBytes || share.CID != "" || share.Uploads < 0 {
				return nil, errors.New("invalid share settings")
			}
			continue
		}
		if _, err := normalizeObjectPath(share.Path); err != nil {
			return nil, errors.New("invalid share path")
		}
		// 0 viewers and an empty expiry mean none (shareTerms).
		if !oneOf(share.Kind, "file", "folder") || share.MaxViewers < 0 || share.MaxViewers > 10000 ||
			(share.PasswordHash != "" && !shareDigest(share.PasswordHash)) ||
			(share.CID != "" && (!validSharedCID(share.CID) || share.MID == "")) {
			return nil, errors.New("invalid share settings")
		}
	}
	return s, nil
}

// An unchanged state is not rewritten: a request that changed nothing durable
// (an upload chunk from a native device) pays no fsync here.
func (s *service) save() error {
	data, err := json.MarshalIndent(s.state, "", "  ")
	if err == nil && bytes.Equal(data, s.stateOnDisk) {
		return nil
	}
	if err == nil {
		err = atomicBytes(filepath.Join(s.cfg.StateDir, "state.json"), data)
	}
	if err != nil {
		s.fatal = true
		return err
	}
	s.stateOnDisk = data
	return nil
}
func (s *service) audit(actor, target, action string) {
	s.state.Events = append(s.state.Events, event{now(), actor, target, action})
	if len(s.state.Events) > 1000 {
		s.state.Events = s.state.Events[len(s.state.Events)-1000:]
	}
}
func (s *service) findDevice(key string) (*user, *device) {
	for _, u := range s.state.Users {
		for _, d := range u.Devices {
			if d.PublicKey == key {
				return u, d
			}
		}
	}
	return nil, nil
}
func (s *service) syncUser(u *user) error {
	// Persist authorization first. Failure to back up cannot resurrect a revoked
	// device; the next request retries mirroring the same monotonic revision.
	if err := s.save(); err != nil {
		return err
	}
	return s.runtime.identity(u)
}
