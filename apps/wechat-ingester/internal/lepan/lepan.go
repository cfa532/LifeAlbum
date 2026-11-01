// Package lepan backs up a conversation's attachments to the user's LePan /
// LifeDrive (Leither) node and turns each into a durable share link, so the
// archive references a preserved copy instead of a file WeChat will later purge.
//
// LePan files are IPFS content-addressed. Backing up an attachment means adding
// it to the node and reading back its CID; the durable public link is then
// composed with no server round-trip:
//
//	https://lepan.org/ipfs/<cid>?name=<url-encoded-filename>&n=<node-id>
//
// (See docs/LIFEDRIVE_SHARED_LINKS.md.) The add itself goes through LifeDrive's
// chunked upload API — upload_begin → upload_write → upload_commit — which
// stages bytes in a scratch MiMei and copies them into the drive; a FilesStat
// on the stored path returns the CID. That wiring is deferred behind the Backend
// interface so the ingester builds and runs without a live node (Leither can be
// down), marking attachments "pending" until a backend is configured.
package lepan

import (
	"errors"
	"fmt"
	"net/url"
	"strings"
)

// ErrNodeUnavailable is returned when no LePan node is configured or reachable.
var ErrNodeUnavailable = errors.New("lepan: no node backend configured (attachment left pending)")

// Backend adds a local file to the user's node and returns its IPFS CID.
type Backend interface {
	// Backup adds localPath to the drive under destPath (e.g.
	// "/WeChat/<conversation>/<file>") and returns the stored content CID.
	Backup(localPath, destPath string) (cid string, err error)
	// NodeID is the provider node id placed in the share link's `n=` field.
	NodeID() string
}

const DefaultBase = "https://lepan.org"

// IPFSShareURL composes the durable LePan link for a backed-up CID. base is
// usually DefaultBase; name is the original filename (optional) and nodeID the
// provider node (optional but recommended so a fresh recipient can fetch it).
func IPFSShareURL(base, cid, name, nodeID string) string {
	if base == "" {
		base = DefaultBase
	}
	u := strings.TrimRight(base, "/") + "/ipfs/" + cid
	q := url.Values{}
	if name != "" {
		q.Set("name", name)
	}
	if nodeID != "" {
		q.Set("n", nodeID)
	}
	if e := q.Encode(); e != "" {
		u += "?" + e
	}
	return u
}

// validCIDChars is a conservative check that a returned CID is well formed
// before it goes into a link (base32/base58 CIDv0/v1 alphabets).
func ValidCID(cid string) bool {
	if len(cid) < 10 || len(cid) > 128 {
		return false
	}
	for _, r := range cid {
		if !(r >= 'a' && r <= 'z' || r >= 'A' && r <= 'Z' || r >= '0' && r <= '9') {
			return false
		}
	}
	return true
}

// Pending is the no-op backend used when no node is configured (Leither down,
// or a key-only prototype run). Backup always reports the attachment pending.
type Pending struct{}

func (Pending) Backup(localPath, destPath string) (string, error) {
	return "", ErrNodeUnavailable
}
func (Pending) NodeID() string { return "" }

// BackupStatus values recorded on each attachment in the manifest.
const (
	StatusPending  = "pending"   // not yet on the node (local copy retained)
	StatusBackedUp = "backed_up" // on the node; lepan_url is live
	StatusMissing  = "missing"   // referenced but not on disk (purged/never downloaded)
)

// CheckConfig validates a backend is usable enough to compose links.
func CheckConfig(b Backend) error {
	if b == nil {
		return ErrNodeUnavailable
	}
	if _, ok := b.(Pending); ok {
		return ErrNodeUnavailable
	}
	if b.NodeID() == "" {
		return fmt.Errorf("lepan: backend has no node id")
	}
	return nil
}
