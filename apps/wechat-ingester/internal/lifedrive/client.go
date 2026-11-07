// Package lifedrive is a minimal LifeDrive device client for the node-side
// ingester. It talks to the node's identity service on its loopback listener
// (`/v1/request`), signing each request with its own enrolled device key the
// same way the phones do (Ed25519 over "lifedrive-request/v1\n" + body). It is
// therefore an ordinary device of one user: it appears in My devices and can be
// revoked there, and it can write only that user's backup area.
package lifedrive

import (
	"bytes"
	"crypto/ed25519"
	"crypto/rand"
	"encoding/base64"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"os"
	"strings"
	"time"
)

// Device is an enrolled device credential. Seed is the Ed25519 private key
// seed; the file holding it is the device's only secret.
type Device struct {
	Endpoint string `json:"endpoint"` // identity service, e.g. http://127.0.0.1:4811
	NodeID   string `json:"node_id"`
	UserID   string `json:"user_id"`
	DeviceID string `json:"device_id"`
	Label    string `json:"label"`
	SyncRoot string `json:"sync_root"`
	Seed     string `json:"seed"`
}

func LoadDevice(path string) (*Device, error) {
	b, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var d Device
	if err := json.Unmarshal(b, &d); err != nil {
		return nil, fmt.Errorf("lifedrive: device file %s: %w", path, err)
	}
	if d.Endpoint == "" || d.NodeID == "" || d.DeviceID == "" || d.SyncRoot == "" {
		return nil, fmt.Errorf("lifedrive: device file %s is incomplete; run enroll again", path)
	}
	return &d, nil
}

func (d *Device) Save(path string) error {
	b, err := json.MarshalIndent(d, "", "  ")
	if err != nil {
		return err
	}
	tmp := path + ".tmp"
	if err := os.WriteFile(tmp, b, 0o600); err != nil {
		return err
	}
	return os.Rename(tmp, path)
}

func (d *Device) key() (ed25519.PrivateKey, error) {
	seed, err := base64.RawURLEncoding.DecodeString(d.Seed)
	if err != nil || len(seed) != ed25519.SeedSize {
		return nil, errors.New("lifedrive: invalid device seed")
	}
	return ed25519.NewKeyFromSeed(seed), nil
}

// Client sends signed requests as one device.
type Client struct {
	ChatRevision int64 // capture's deletion revision, checked again when staged bytes commit
	Device       *Device
	generation   string // content_generation, learned from content.state
	http         *http.Client
}

func NewClient(d *Device) *Client {
	return &Client{Device: d, http: &http.Client{Timeout: 10 * time.Minute}}
}

// Call runs one operation. chunk, when non-nil, travels inside the signed body.
func (c *Client) Call(op string, values map[string]string, chunk []byte) (map[string]any, error) {
	key, err := c.Device.key()
	if err != nil {
		return nil, err
	}
	return call(c.http, c.Device.Endpoint, c.Device.NodeID, key, op, c.withGeneration(values), chunk)
}

// Backup runs an operation in the backup storage area.
func (c *Client) Backup(op string, values map[string]string, chunk []byte) (map[string]any, error) {
	v := map[string]string{"storage_area": "backups"}
	for k, x := range values {
		v[k] = x
	}
	return c.Call(op, v, chunk)
}

func (c *Client) withGeneration(values map[string]string) map[string]string {
	v := map[string]string{}
	for k, x := range values {
		v[k] = x
	}
	if c.generation != "" {
		v["content_generation"] = c.generation
	}
	return v
}

// Open learns the user's content generation, which every write must carry.
func (c *Client) Open() error {
	res, err := c.Call("content.state", nil, nil)
	if err != nil {
		return err
	}
	c.generation = fmt.Sprint(res["generation"])
	return nil
}

func call(hc *http.Client, endpoint, nodeID string, key ed25519.PrivateKey, op string, values map[string]string, chunk []byte) (map[string]any, error) {
	if values == nil {
		values = map[string]string{}
	}
	nonce := make([]byte, 16)
	if _, err := rand.Read(nonce); err != nil {
		return nil, err
	}
	body := map[string]any{"op": op, "node_id": nodeID, "time": time.Now().Unix(), "nonce": hex.EncodeToString(nonce), "values": values}
	if chunk != nil {
		body["chunk"] = chunk // encoding/json writes []byte as standard base64, as the service expects
	}
	raw, err := json.Marshal(body)
	if err != nil {
		return nil, err
	}
	sig := ed25519.Sign(key, append([]byte("lifedrive-request/v1\n"), raw...))
	req, err := http.NewRequest(http.MethodPost, strings.TrimRight(endpoint, "/")+"/v1/request", bytes.NewReader(raw))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Content-Type", "application/json")
	req.Header.Set("X-LifeDrive-Key", base64.RawURLEncoding.EncodeToString(key.Public().(ed25519.PublicKey)))
	req.Header.Set("X-LifeDrive-Signature", base64.RawURLEncoding.EncodeToString(sig))
	resp, err := hc.Do(req)
	if err != nil {
		return nil, fmt.Errorf("lifedrive: %s: %w", op, err)
	}
	defer resp.Body.Close()
	b, _ := io.ReadAll(io.LimitReader(resp.Body, 32<<20))
	var reply struct {
		Success bool           `json:"success"`
		Data    map[string]any `json:"data"`
		Error   struct {
			Code string `json:"code"`
		} `json:"error"`
	}
	if json.Unmarshal(b, &reply) != nil {
		return nil, fmt.Errorf("lifedrive: %s: HTTP %d: %s", op, resp.StatusCode, strings.TrimSpace(string(b)))
	}
	if !reply.Success {
		return nil, fmt.Errorf("lifedrive: %s: %s", op, reply.Error.Code)
	}
	if reply.Data == nil {
		reply.Data = map[string]any{}
	}
	return reply.Data, nil
}

// Enroll claims a device invitation (the JSON a phone shares from My devices)
// with a fresh key, waits for the user to approve it on that phone, names the
// device's top-level backup folder, and returns the credential. waiting is
// told the verification code to compare on the phone. save is called with the
// key before waiting: once requested, the approval binds that key, so losing it
// would leave an approved device nobody can use.
func Enroll(endpoint string, invitation []byte, label string, save func(*Device) error, waiting func(code string)) (*Device, error) {
	var inv struct {
		Type      string `json:"type"`
		NodeID    string `json:"node_id"`
		RequestID string `json:"request_id"`
		Secret    string `json:"secret"`
	}
	if err := json.Unmarshal(invitation, &inv); err != nil {
		return nil, fmt.Errorf("lifedrive: invitation is not JSON: %w", err)
	}
	if inv.Type != "lifedrive-user-identity" || inv.NodeID == "" || inv.RequestID == "" || inv.Secret == "" {
		return nil, errors.New("lifedrive: not a device invitation (on your phone: My devices → add a device)")
	}
	pub, key, err := ed25519.GenerateKey(rand.Reader)
	if err != nil {
		return nil, err
	}
	_ = pub
	hc := &http.Client{Timeout: time.Minute}
	res, err := call(hc, endpoint, inv.NodeID, key, "devices.request_binding",
		map[string]string{"request_id": inv.RequestID, "secret": inv.Secret, "label": label, "platform": "desktop"}, nil)
	if err != nil {
		return nil, err
	}
	d := &Device{Endpoint: endpoint, NodeID: inv.NodeID, Label: label, Seed: base64.RawURLEncoding.EncodeToString(key.Seed())}
	if err := save(d); err != nil {
		return nil, err
	}
	waiting(fmt.Sprint(res["verification_code"]))
	deadline := time.Now().Add(10 * time.Minute)
	for time.Now().Before(deadline) {
		time.Sleep(3 * time.Second)
		res, err = call(hc, endpoint, inv.NodeID, key, "devices.binding_status", map[string]string{"request_id": inv.RequestID}, nil)
		if err != nil {
			// The node can stall while it commits the approval; keep asking
			// until the request itself expires.
			continue
		}
		if uid, _ := res["user_id"].(string); uid != "" {
			d.UserID = uid
			d.DeviceID, _ = res["device_id"].(string)
			// One top-level folder of its own, named for the device, as a
			// phone's Auto sync does; the Synced page shows it by this label.
			d.SyncRoot = "/" + cleanFolder(label)
			if err := save(d); err != nil {
				return nil, err
			}
			c := NewClient(d)
			for {
				err := c.Open()
				if err == nil {
					_, err = c.Call("devices.set_sync_root", map[string]string{"path": d.SyncRoot}, nil)
				}
				if err == nil {
					return d, nil
				}
				if time.Now().After(deadline) {
					return nil, err
				}
				time.Sleep(3 * time.Second)
			}
		}
	}
	return nil, errors.New("lifedrive: not approved within 10 minutes; create a new invitation and run enroll again")
}

func cleanFolder(label string) string {
	s := strings.Map(func(r rune) rune {
		if r == '/' || r == '\\' || r < 32 {
			return '-'
		}
		return r
	}, strings.TrimSpace(label))
	if s == "" || s == "." || s == ".." {
		s = "WeChat backup"
	}
	return s
}
