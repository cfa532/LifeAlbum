package main

import (
	"context"
	"encoding/json"
	"errors"
	"net"
	"sync"
	"sync/atomic"
	"time"

	"github.com/hirochachacha/go-smb2"
)

// A fullscreen media file arrives as several network.read chunks. Each one
// used to resolve, dial, negotiate, sign in, mount and tear down a complete
// SMB session, so every 4 MiB chunk paid a full connection handshake before
// its first byte. The pool keeps a small set of mounted sessions per drive --
// keyed by everything that builds the connection -- and hands out an idle one
// first, so a request normally owns its own connection's credits, and a cover
// worker's next job reuses the session its last one warmed instead of signing
// in again. Each request still opens its own file handle and version-checks
// its file before and after reading.
//
// The pool lock is a leaf: nothing inside it takes s.mu, so the eviction that
// runs under s.mu (connection removal) cannot deadlock against requests that
// arrive holding it and release it for SMB I/O.
type networkSMBPool struct {
	mu      sync.Mutex
	entries map[string][]*networkSMBEntry
}

type networkSMBEntry struct {
	key      string
	share    *smb2.Share
	session  *smb2.Session
	conn     net.Conn
	lastUsed time.Time
	inUse    int
}

const (
	// The sweeper closes sessions idle this long. An entry whose operation is
	// still running is never dropped.
	networkSMBIdle = 2 * time.Minute
	// Sessions kept per drive: the foreground burst plus the cover workers,
	// each on its own connection so parallel reads keep their own credits.
	networkSMBPerDrive   = 6
	networkSMBSweepEvery = 30 * time.Second
)

// The connection identity: host, share and credentials exactly as stored,
// without decrypting the password, so removal can evict by the same key the
// read path used. The stored secret is immutable for a drive's lifetime, and
// a replaced connection (same id, different credentials) gets a fresh session
// through the same key change.
func smbPoolKey(n networkDrive) string {
	value, _ := json.Marshal([]any{n.Host, n.Share, n.Username, n.Domain, n.Guest, n.Secret})
	return digest(string(value))
}

// acquire returns a mounted session for the drive: an idle pooled one when
// there is one, a newly connected one while the drive is under its session
// cap, and otherwise its most recently used session shared. The returned
// entry has its use count raised; release it when the operation finishes.
// fresh reports whether the session was established by this call, which tells
// the caller whether an error justifies one retry on a new connection.
func (p *networkSMBPool) acquire(ctx context.Context, n networkDrive, password string) (*networkSMBEntry, bool, error) {
	key := smbPoolKey(n)
	p.mu.Lock()
	defer p.mu.Unlock()
	list := p.entries[key]
	for i := len(list) - 1; i >= 0; i-- {
		if entry := list[i]; entry.inUse == 0 {
			entry.inUse++
			entry.lastUsed = time.Now()
			return entry, false, nil
		}
	}
	if len(list) < networkSMBPerDrive {
		session, conn, err := dialNetworkSMB(ctx, n, password)
		if err != nil {
			return nil, false, err
		}
		share, err := session.Mount(n.Share)
		if err != nil {
			_ = session.Logoff()
			_ = conn.Close()
			return nil, false, errors.New("Cannot open this share. Check its name and permissions.")
		}
		if p.entries == nil {
			p.entries = map[string][]*networkSMBEntry{}
		}
		entry := &networkSMBEntry{key: key, share: share, session: session, conn: conn, lastUsed: time.Now(), inUse: 1}
		p.entries[key] = append(list, entry)
		return entry, true, nil
	}
	entry := list[len(list)-1]
	entry.inUse++
	entry.lastUsed = time.Now()
	return entry, false, nil
}

func (p *networkSMBPool) release(entry *networkSMBEntry) {
	p.mu.Lock()
	defer p.mu.Unlock()
	entry.inUse--
	entry.lastUsed = time.Now()
}

// evict closes every session a key names, if the pool still holds them.
// Closing runs off the lock; a request still running on one of them fails and
// retries on a fresh connection.
func (p *networkSMBPool) evict(key string) {
	p.mu.Lock()
	stale := p.entries[key]
	delete(p.entries, key)
	p.mu.Unlock()
	for _, entry := range stale {
		go entry.close()
	}
}

// evictEntry closes one failed session, and only if the pool still holds that
// exact entry: a concurrent retry may already have established a replacement
// under the same key, which must survive.
func (p *networkSMBPool) evictEntry(entry *networkSMBEntry) {
	p.mu.Lock()
	var drop *networkSMBEntry
	list := p.entries[entry.key]
	for i, candidate := range list {
		if candidate == entry {
			drop = candidate
			p.entries[entry.key] = append(list[:i:i], list[i+1:]...)
			break
		}
	}
	p.mu.Unlock()
	if drop != nil {
		go drop.close()
	}
}

// sweep closes sessions idle past the limit. Never called with s.mu held.
func (p *networkSMBPool) sweep(now time.Time) {
	p.mu.Lock()
	defer p.mu.Unlock()
	for key, list := range p.entries {
		kept := list[:0]
		for _, entry := range list {
			if entry.inUse == 0 && now.Sub(entry.lastUsed) >= networkSMBIdle {
				go entry.close()
				continue
			}
			kept = append(kept, entry)
		}
		if len(kept) == 0 {
			delete(p.entries, key)
		} else {
			p.entries[key] = kept
		}
	}
}

func (e *networkSMBEntry) close() {
	_ = e.share.Umount()
	_ = e.session.Logoff()
	_ = e.conn.Close()
}

// The instants of the last foreground SMB operation and the last foreground
// read of file bytes. Cover workers pause after either: a browse holds them
// briefly so a freshly opened folder's covers start promptly, while a
// streaming read holds them for a whole chunk sequence -- the share serializes
// reads, and one cover slotted between two chunks of a fullscreen original is
// felt as half-speed loading.
var (
	foregroundSMB  atomic.Int64
	foregroundRead atomic.Int64
)

func markForegroundSMB(read bool) {
	now := time.Now().UnixNano()
	foregroundSMB.Store(now)
	if read {
		foregroundRead.Store(now)
	}
}

func foregroundSMBIdle() time.Duration  { return time.Since(time.Unix(0, foregroundSMB.Load())) }
func foregroundReadIdle() time.Duration { return time.Since(time.Unix(0, foregroundRead.Load())) }
