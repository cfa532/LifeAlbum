package main

import (
	"crypto/ed25519"
	"encoding/base64"
	"errors"
	"strconv"
	"strings"
)

// A browser proves its ephemeral key in the QR. Only a signed request from an
// existing manager assigns that key to a user. No invitation file is needed.
func (s *service) pairBrowser(u *user, d *device, v map[string]string) (any, error) {
	if !d.Manager || !mobile(d) {
		return nil, errors.New("approve browser pairing from a mobile device manager")
	}
	id, key := v["request_id"], v["public_key"]
	requestBytes, idErr := base64.RawURLEncoding.DecodeString(id)
	publicKey, keyErr := base64.RawURLEncoding.DecodeString(key)
	sig, sigErr := base64.RawURLEncoding.DecodeString(v["signature"])
	expires, expErr := strconv.ParseInt(v["expires"], 10, 64)
	if idErr != nil || len(requestBytes) != 32 || base64.RawURLEncoding.EncodeToString(requestBytes) != id || keyErr != nil || len(publicKey) != ed25519.PublicKeySize || base64.RawURLEncoding.EncodeToString(publicKey) != key || sigErr != nil || expErr != nil || !label(v["label"]) || expires <= now() || expires > now()+600 {
		return nil, errors.New("invalid or expired browser code")
	}
	proof := strings.Join([]string{"lifedrive-browser-pair/v1", id, s.cfg.NodeID, s.cfg.AppID, key, v["expires"], v["label"]}, "\n")
	if !ed25519.Verify(publicKey, []byte(proof), sig) {
		return nil, errors.New("invalid browser proof")
	}
	if existing := s.state.Invitations[id]; existing != nil {
		if existing.Kind == "browser" && existing.UserID == u.ID && existing.PublicKey == key && existing.State == "active" && active(u.Devices[existing.DeviceID]) {
			return map[string]any{"updated": true}, s.syncUser(u)
		}
		return nil, errors.New("browser code already used")
	}
	if owner, _ := s.findDevice(key); owner != nil {
		return nil, errors.New("generate a new browser code")
	}
	for id, invite := range s.state.Invitations {
		if !(invite.Review && invite.Expires == 0) && invite.Expires < now() && invite.State != "reserved" {
			delete(s.state.Invitations, id)
		}
	}
	if len(u.Devices) >= 256 || len(s.state.Invitations) >= 100 {
		return nil, errors.New("device or invitation limit reached")
	}
	deviceID := randomID()
	deviceLabel := browserDeviceLabel(u, v["label"])
	u.Devices[deviceID] = &device{ID: deviceID, PublicKey: key, Label: deviceLabel, Platform: "browser", State: "active", AddedAt: now(), ExpiresAt: now() + browserSessionIdleSeconds}
	s.state.Invitations[id] = &invitation{ID: id, Kind: "browser", UserID: u.ID, Issuer: d.ID, Expires: expires, PublicKey: key, Label: deviceLabel, Platform: "browser", DeviceID: deviceID, State: "active"}
	u.Revision++
	s.audit(d.ID, deviceID, "devices.pair_browser")
	return map[string]any{"updated": true}, s.syncUser(u)
}

// Browser storage is separate on each machine. Resolve generated-name counters
// against the user's device list under the service lock, after checking the
// signed original label. Include expired/revoked devices to avoid reusing names.
func browserDeviceLabel(u *user, requested string) string {
	cut := strings.LastIndexByte(requested, ' ')
	if cut < 0 {
		return requested
	}
	prefix := requested[:cut]
	generated := false
	for _, browser := range []string{"Edge", "Opera", "Samsung Internet", "Firefox", "Chrome", "Safari", "Chromium", "Browser"} {
		for _, machine := range []string{"iPad", "iPhone", "Android phone", "Android tablet", "Chromebook", "Mac", "Windows PC", "Linux PC", "Computer"} {
			if prefix == browser+" "+machine {
				generated = true
			}
		}
	}
	sequence, err := strconv.ParseUint(requested[cut+1:], 10, 64)
	if !generated || err != nil || sequence == 0 {
		return requested
	}
	for _, existing := range u.Devices {
		if !strings.HasPrefix(existing.Label, prefix+" ") {
			continue
		}
		previous, err := strconv.ParseUint(strings.TrimPrefix(existing.Label, prefix+" "), 10, 64)
		if err == nil && previous >= sequence && previous < ^uint64(0) {
			sequence = previous + 1
		}
	}
	return prefix + " " + strconv.FormatUint(sequence, 10)
}

func (s *service) browserStatus(key string, v map[string]string) (any, error) {
	i := s.state.Invitations[v["request_id"]]
	if i == nil {
		return map[string]any{"status": "pending"}, nil
	}
	if i.Kind != "browser" || i.PublicKey != key || i.Expires <= now() {
		return nil, errors.New("browser code expired or already used")
	}
	u, d := s.findDevice(key)
	if u == nil || u.ID != i.UserID || u.State != "active" || !active(d) || d.ID != i.DeviceID {
		return nil, errors.New("browser access revoked")
	}
	return s.binding(u, d), nil
}
