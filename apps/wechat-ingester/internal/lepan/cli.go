package lepan

import (
	"fmt"
	"os/exec"
	"regexp"
	"strings"
	"sync"
)

// cidPattern matches a CIDv0 (Qm…) or a common CIDv1 base32 (bafy…/bafk…).
var cidPattern = regexp.MustCompile(`Qm[1-9A-HJ-NP-Za-km-z]{44}|ba[a-z2-7]{48,}`)

// CLIBackend adds files to the local Leither node by shelling to the Leither
// binary on the node (`ipfs add` → CID, `ipfs pin add` to persist), and reads
// the node id with `getvar hostid`. This is the node-side path: it runs beside
// Leither as the node operator and needs no RPC/auth reimplementation.
//
// NOTE: the exact `ipfs add` stdout and `getvar hostid` formats are confirmed on
// first live run against the node; parsing here is defensive (CID by pattern,
// hostid as the last token). Verified syntax from the Leither reference:
// `./Leither ipfs add <file>`, `./Leither ipfs pin add ipfs/<cid>`,
// `./Leither getvar hostid` (path spelling `ipfs/<cid>`, no leading slash).
type CLIBackend struct {
	Bin  string // path to the Leither binary on the node
	node string // node id for ?n= ; discovered via getvar hostid if empty
	mu   sync.Mutex
}

// NewCLIBackend builds a CLI backend. nodeID may be empty (discovered lazily).
func NewCLIBackend(bin, nodeID string) *CLIBackend {
	return &CLIBackend{Bin: bin, node: nodeID}
}

func (c *CLIBackend) run(args ...string) (string, error) {
	out, err := exec.Command(c.Bin, args...).CombinedOutput()
	return string(out), err
}

// Backup adds localPath to the node and pins it, returning the content CID.
// destPath is unused for content-addressed storage (kept for the interface).
func (c *CLIBackend) Backup(localPath, destPath string) (string, error) {
	out, err := c.run("ipfs", "add", localPath)
	if err != nil {
		return "", fmt.Errorf("lepan: ipfs add %q: %v: %s", localPath, err, strings.TrimSpace(out))
	}
	cid := cidPattern.FindString(out)
	if cid == "" {
		return "", fmt.Errorf("lepan: no CID in `ipfs add` output: %s", strings.TrimSpace(out))
	}
	// Pin so the block survives GC and is served at /ipfs/<cid>. Best-effort:
	// a changed/identical already-pinned CID is cheap, and a pin failure is
	// reported but does not void the add.
	if pout, perr := c.run("ipfs", "pin", "add", "ipfs/"+cid); perr != nil {
		return cid, fmt.Errorf("lepan: added %s but pin failed: %v: %s", cid, perr, strings.TrimSpace(pout))
	}
	return cid, nil
}

// NodeID returns the node id for the share link's ?n=, discovering it once via
// `getvar hostid` when not provided.
func (c *CLIBackend) NodeID() string {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.node != "" {
		return c.node
	}
	if out, err := c.run("getvar", "hostid"); err == nil {
		c.node = lastToken(out)
	}
	return c.node
}

// lastToken returns the final whitespace-delimited token of s (the node id is
// printed at the end of `getvar hostid`; confirmed/adjusted on first live run).
func lastToken(s string) string {
	fields := strings.Fields(s)
	if len(fields) == 0 {
		return ""
	}
	return fields[len(fields)-1]
}
