package main

import (
	"crypto/aes"
	"crypto/cipher"
	"crypto/rand"
	"encoding/base64"
	"encoding/json"
	"errors"
	"os"
	"path/filepath"
)

type recoveryFile struct {
	TransportKey string `json:"transport_key,omitempty"`
	Transport    string `json:"transport,omitempty"`
	Type         string `json:"type"`
	Version      int    `json:"version"`
	NodeID       string `json:"node_id"`
	UserID       string `json:"user_id"`
	Endpoint     string `json:"endpoint"`
	Fingerprint  string `json:"certificate_sha256"`
	Nonce        []byte `json:"nonce"`
	Ciphertext   []byte `json:"ciphertext"`
}
type recoveryPayload struct {
	User      *user  `json:"user"`
	Authority []byte `json:"authority"`
}

func (s *service) recovery(u *user, d *device) (any, error) {
	secret := randomID()
	key, _ := base64.RawURLEncoding.DecodeString(secret)
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, err
	}
	aead, err := cipher.NewGCM(block)
	if err != nil {
		return nil, err
	}
	authority, err := os.ReadFile(filepath.Join(s.cfg.StateDir, "authorities", u.ID, "authority.key"))
	if err != nil {
		return nil, errors.New("recovery authority unavailable")
	}
	payload, err := json.Marshal(recoveryPayload{u, authority})
	if err != nil {
		return nil, err
	}
	nonce := make([]byte, aead.NonceSize())
	if _, err = rand.Read(nonce); err != nil {
		return nil, err
	}
	aad := []byte("lifedrive-recovery/v1:" + s.cfg.NodeID + ":" + u.ID)
	file := recoveryFile{base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), s.cfg.Transport, "lifedrive-recovery", 1, s.cfg.NodeID, u.ID, s.cfg.PublicURL, s.fingerprint, nonce, aead.Seal(nil, nonce, payload, aad)}
	if s.state.RecoveryHashes == nil {
		s.state.RecoveryHashes = map[string]string{}
	}
	s.state.RecoveryHashes[u.ID] = digest(secret)
	s.audit(d.ID, u.ID, "recovery.export")
	return map[string]any{"file": file, "recovery_secret": secret}, nil
}
func (s *service) restore(key string, v map[string]string) (any, error) {
	var file recoveryFile
	if json.Unmarshal([]byte(v["file"]), &file) != nil || file.Type != "lifedrive-recovery" || file.Version != 1 || file.NodeID != s.cfg.NodeID {
		return nil, errors.New("invalid recovery backup")
	}
	u := s.state.Users[file.UserID]
	if u != nil {
		unlock := s.lockDrive(u.DriveMID)
		defer unlock()
	}
	if s.fatal {
		return nil, errors.New("identity state unavailable")
	}
	if u == nil || u.State != "active" || s.state.RecoveryHashes[u.ID] != digest(v["recovery_secret"]) {
		return nil, errors.New("recovery secret expired or incorrect")
	}
	if existing, _ := s.findDevice(key); existing != nil {
		return nil, errors.New("recovery requires a new device key")
	}
	if !label(v["label"]) || (v["platform"] != "ios" && v["platform"] != "android") {
		return nil, errors.New("recover using the mobile app")
	}
	secret, err := base64.RawURLEncoding.DecodeString(v["recovery_secret"])
	if err != nil || len(secret) != 32 {
		return nil, errors.New("invalid recovery secret")
	}
	block, _ := aes.NewCipher(secret)
	aead, _ := cipher.NewGCM(block)
	if len(file.Nonce) != aead.NonceSize() {
		return nil, errors.New("invalid recovery backup")
	}
	plain, err := aead.Open(nil, file.Nonce, file.Ciphertext, []byte("lifedrive-recovery/v1:"+s.cfg.NodeID+":"+u.ID))
	if err != nil {
		return nil, errors.New("recovery backup authentication failed")
	}
	var payload recoveryPayload
	if json.Unmarshal(plain, &payload) != nil || payload.User == nil || payload.User.ID != u.ID || payload.User.AuthorityUID != u.AuthorityUID {
		return nil, errors.New("recovery authority mismatch")
	}
	// Recover forward from current protected state, never the old device list.
	for _, d := range u.Devices {
		if active(d) {
			d.State = "revoked"
			d.RevokedAt = now()
		}
	}
	d := &device{ID: randomID(), PublicKey: key, Label: v["label"], Platform: v["platform"], Manager: true, State: "active", AddedAt: now()}
	u.Devices[d.ID] = d
	u.Revision++
	delete(s.state.RecoveryHashes, u.ID)
	for id, invitation := range s.state.Invitations {
		if invitation.UserID == u.ID && invitation.State != "active" {
			delete(s.state.Invitations, id)
		}
	}
	for id, t := range s.tickets {
		if t.UserID == u.ID {
			delete(s.tickets, id)
		}
	}
	for id, a := range s.uploads {
		if a.UserID == u.ID {
			s.discardUpload(id, u, a)
			delete(s.uploads, id)
		}
	}
	s.audit(d.ID, u.ID, "recovery.restore")
	if err = s.syncUser(u); err != nil {
		return nil, err
	}
	return s.binding(u, d), nil
}
