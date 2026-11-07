package main

import (
	"errors"
	"path"
	"strings"
)

// Only opaque conversation IDs and deletion times are stored; the node never receives chat text or archive keys.
type chatDeletionPolicy struct {
	Revision   int64            `json:"revision"`
	Cutoffs    map[string]int64 `json:"cutoffs"`
	Operations map[string]int64 `json:"operations,omitempty"`
}

func hexChatID(s string, n int) bool {
	if len(s) != n {
		return false
	}
	for _, c := range s {
		if !(c >= '0' && c <= '9' || c >= 'a' && c <= 'f') {
			return false
		}
	}
	return true
}
func chatArchivePath(value string) string {
	if !validPath(value) || path.Clean(value) != value {
		return ""
	}
	parts := strings.Split(strings.TrimPrefix(value, "/"), "/")
	if len(parts) != 3 || parts[1] != "WeChat" || !hexChatID(parts[2], 16) {
		return ""
	}
	return value
}
func archiveForUpload(area, target string) string {
	if area != "backups" {
		return ""
	}
	parts := strings.Split(strings.TrimPrefix(target, "/"), "/")
	if len(parts) < 4 {
		return ""
	}
	return chatArchivePath("/" + strings.Join(parts[:3], "/"))
}
func chatRevision(u *user, archive string) int64 {
	if p := u.ChatDeletions[archive]; p != nil {
		return p.Revision
	}
	return 0
}
func currentChatUpload(u *user, a upload) bool {
	archive := archiveForUpload(a.Area, a.Target)
	return archive == "" || a.ChatRevision == chatRevision(u, archive)
}

// Caller holds s.mu. Capture commits and deletion use the same drive gate, so an older accepted upload cannot race a deletion back into the live catalog.
func (s *service) chatDeletion(u *user, d *device, r request) (map[string]any, error) {
	if r.Values["storage_area"] != "backups" {
		return nil, errors.New("chat operations require backup storage")
	}
	archive := chatArchivePath(r.Values["archive"])
	if archive == "" {
		return nil, errors.New("invalid chat archive")
	}
	if r.Op == "chat.deletions" {
		p := u.ChatDeletions[archive]
		if p == nil {
			return map[string]any{"revision": int64(0), "cutoffs": map[string]int64{}}, nil
		}
		copy := map[string]int64{}
		for id, t := range p.Cutoffs {
			copy[id] = t
		}
		return map[string]any{"revision": p.Revision, "cutoffs": copy}, nil
	}
	id := r.Values["chat_id"]
	if !hexChatID(id, 64) {
		return nil, errors.New("invalid conversation")
	}
	unlock := s.lockDrive(u.DriveMID)
	defer unlock()
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked")
	}
	owner, err := storageUser(u, "backups")
	if err != nil {
		return nil, err
	}
	s.mu.Unlock()
	err = s.runtime.readCatalog(owner, func(ix *catalogIndex) error {
		_, e := catalogResolve(ix, "backups", archive+"/index.json.enc")
		return e
	})
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if s.fatal || u.State != "active" || !active(d) {
		return nil, errors.New("device access revoked")
	}
	if u.ChatDeletions == nil {
		u.ChatDeletions = map[string]*chatDeletionPolicy{}
	}
	policy := u.ChatDeletions[archive]
	if policy == nil {
		policy = &chatDeletionPolicy{Cutoffs: map[string]int64{}, Operations: map[string]int64{}}
		u.ChatDeletions[archive] = policy
	}
	op := r.Values["operation_id"]
	if op == "" {
		op = r.Nonce
	}
	if policy.Cutoffs == nil {
		policy.Cutoffs = map[string]int64{}
	}
	if policy.Operations == nil {
		policy.Operations = map[string]int64{}
	}
	receipt := digest(archive + "\x00" + id + "\x00" + op)
	if _, done := policy.Operations[receipt]; !done {
		if len(policy.Cutoffs) >= 50000 && policy.Cutoffs[id] == 0 {
			return nil, errors.New("chat deletion limit reached")
		}
		policy.Cutoffs[id] = max(policy.Cutoffs[id], now())
		policy.Revision++
		policy.Operations[receipt] = now()
		for old, t := range policy.Operations {
			if t < now()-14*86400 {
				delete(policy.Operations, old)
			}
		}
		// The cutoff is durable before removing messages. Retrying after an uncertain catalog write retains this exact cutoff.
		if err = s.save(); err != nil {
			return nil, err
		}
	}
	revision, cutoff := policy.Revision, policy.Cutoffs[id]
	values := map[string]string{"path": archive + "/chats/" + id}
	s.mu.Unlock()
	_, err = s.runtime.writeCatalog(owner, "chat-delete:"+receipt, "", func(tx *catalogTx) (map[string]any, error) {
		folder, e := catalogResolve(tx, "backups", values["path"])
		if e == nil {
			budget := 100000
			if e = tx.purge(folder, &budget); e != nil {
				return nil, e
			}
		}
		return map[string]any{"deleted": true, "cutoff": cutoff, "revision": revision}, nil
	})
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	s.wakeCommits()
	return map[string]any{"deleted": true, "cutoff": cutoff, "revision": revision}, nil
}
