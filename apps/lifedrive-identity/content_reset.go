package main

import (
	"encoding/json"
	"errors"
	"fmt"
	"net/url"
	"os"
	"path/filepath"
	"sort"
)

// This operator-only command is outside the client API. The durable marker
// prevents startup after an interrupted reset. Retries retain all targets.
type contentReset struct {
	Generations             map[string]uint64 `json:"generations"`
	Mode                    string            `json:"mode"`
	At                      int64             `json:"at"`
	NodeID                  string            `json:"node_id"`
	Containers              map[string]string `json:"containers"` // MID -> user ID
	Scratch                 map[string]string `json:"scratch"`
	Shares                  []managedShare    `json:"shares"`
	Users, Devices, Uploads int
}

func resetDriveContent(configPath, expectedNode, mode string, recordOnly bool) error {
	if mode != "rebuild" && mode != "empty" {
		return errors.New("reset-mode must be rebuild or empty")
	}
	raw, err := os.ReadFile(configPath)
	if err != nil {
		return err
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return err
	}
	upstream, err := url.Parse(cfg.Upstream)
	if err != nil || upstream.Scheme != "http" || (upstream.Hostname() != "127.0.0.1" && upstream.Hostname() != "::1") || upstream.User != nil {
		return errors.New("reset requires the configured loopback Leither endpoint")
	}
	if !validMID(expectedNode) || cfg.NodeID != expectedNode || !filepath.IsAbs(cfg.StateDir) || !filepath.IsAbs(cfg.LeitherRoot) {
		return errors.New("reset requires the exact configured node identity and absolute private paths")
	}
	lock, err := os.OpenFile(filepath.Join(cfg.StateDir, "service.lock"), os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return err
	}
	defer lock.Close()
	if lockFileExclusive(lock) != nil {
		return errors.New("stop only the LifeDrive identity service before resetting content")
	}
	statePath := filepath.Join(cfg.StateDir, "state.json")
	if _, err := os.Stat(statePath); err != nil {
		return err
	}
	st, err := loadState(statePath, cfg.NodeID)
	if err != nil {
		return err
	}
	rt := newRuntime(cfg)
	actualNode, err := rt.rpc.GetVar("", "hostid")
	if err != nil || fmt.Sprint(actualNode) != expectedNode {
		return errors.New("live Leither node identity does not match reset target")
	}
	s := &service{cfg: cfg, state: st, runtime: rt}
	marker := filepath.Join(cfg.StateDir, "content-reset.json")
	if recordOnly {
		if _, err := os.Stat(marker); !errors.Is(err, os.ErrNotExist) {
			return errors.New("finish pending reset first")
		}
		at := int64(0)
		for _, e := range st.Events {
			if e.Action == "content.reset" && e.At > at {
				at = e.At
			}
		}
		if at == 0 {
			return errors.New("no completed content reset exists")
		}
		changed := false
		for _, u := range st.Users {
			if u.ContentResetAt >= at {
				continue
			}
			u.ContentGeneration++
			u.ContentResetAt = at
			u.ContentResetMode = mode
			changed = true
		}
		if changed {
			if err := atomicJSON(statePath, st); err != nil {
				return err
			}
		}
		fmt.Println("Completed reset recorded; content and local originals unchanged")
		return nil
	}
	plan := contentReset{NodeID: cfg.NodeID, Containers: map[string]string{}, Scratch: map[string]string{}, Users: len(st.Users)}
	if raw, err := os.ReadFile(marker); err == nil {
		if json.Unmarshal(raw, &plan) != nil || plan.NodeID != cfg.NodeID || plan.Containers == nil || plan.Scratch == nil {
			return errors.New("invalid content reset journal")
		}
	} else if !errors.Is(err, os.ErrNotExist) {
		return err
	} else {
		for _, u := range st.Users {
			plan.Devices += len(u.Devices)
			for _, mid := range append([]string{u.DriveMID}, s.backupContainers(u)...) {
				plan.Containers[mid] = u.ID
			}
		}
		uploads := map[string]upload{}
		if raw, err := os.ReadFile(filepath.Join(cfg.StateDir, "uploads.json")); err == nil {
			if json.Unmarshal(raw, &uploads) != nil {
				return errors.New("invalid upload journal")
			}
		} else if !errors.Is(err, os.ErrNotExist) {
			return err
		}
		plan.Uploads = len(uploads)
		for _, a := range uploads {
			if a.Scratch != "" {
				plan.Scratch[a.Scratch] = a.UserID
			}
		}
		for _, a := range st.LinkUploads {
			if a.Scratch != "" {
				share := st.Shares[a.Token]
				if share == nil {
					return errors.New("upload link owner unavailable")
				}
				plan.Scratch[a.Scratch] = share.UserID
			}
		}
		for _, share := range st.Shares {
			plan.Shares = append(plan.Shares, *share)
		}
	}
	// Validate every target before any destructive call; never reset identity
	// or application containers, even if a content record accidentally names one.
	protected := map[string]bool{cfg.AppID: true}
	for _, u := range st.Users {
		protected[u.IdentityMID], protected[u.RootMID] = true, true
	}
	for _, targets := range []map[string]string{plan.Containers, plan.Scratch} {
		for mid, uid := range targets {
			if !validMID(mid) || protected[mid] || st.Users[uid] == nil {
				return errors.New("invalid or protected content reset target")
			}
		}
	}
	for mid := range plan.Scratch {
		if plan.Containers[mid] != "" {
			return errors.New("scratch target overlaps a drive")
		}
	}
	for _, share := range plan.Shares {
		if st.Users[share.UserID] == nil || !shareToken(share.Token) || (share.MID != "" && (!validMID(share.MID) || protected[share.MID] || plan.Containers[share.MID] != "")) {
			return errors.New("invalid share cleanup target")
		}
	}
	// A reset must use existing authority, never mint a replacement key.
	for _, u := range st.Users {
		if _, err := os.Stat(filepath.Join(cfg.StateDir, "authorities", u.ID, "authority.key")); err != nil {
			return errors.New("existing user authority unavailable")
		}
		if _, err := rt.login(u); err != nil {
			return errors.New("existing user authority login failed")
		}
	}
	if plan.Generations == nil {
		plan.Generations = map[string]uint64{}
		plan.Mode = mode
		plan.At = now()
		for _, u := range st.Users {
			plan.Generations[u.ID] = u.ContentGeneration + 1
		}
	}
	if plan.Mode != mode {
		return errors.New("reset mode differs from pending reset")
	}
	if err := atomicJSON(marker, plan); err != nil {
		return err
	}
	for _, u := range st.Users {
		u.ContentGeneration = plan.Generations[u.ID]
		u.ContentResetMode = plan.Mode
		u.ContentResetAt = plan.At
	}
	for _, r := range st.Shares {
		r.Revoked = true
	}
	if err := atomicJSON(statePath, st); err != nil {
		return err
	}
	for i, share := range plan.Shares {
		if share.Kind != "upload" && share.NetworkDrive == "" {
			if err := rt.removeManagedShare(st.Users[share.UserID], share); err != nil {
				return fmt.Errorf("share cleanup %d failed: %w", i+1, err)
			}
		}
	}
	fmt.Printf("Published shares cleared: %d\n", len(plan.Shares))
	for _, u := range st.Users {
		sid, err := rt.login(u)
		if err != nil {
			return err
		}
		if err := rt.removeContentTree(sid, "/lifedrive-unions/"+u.ID); err != nil {
			return err
		}
	}
	for mid, uid := range plan.Scratch {
		sid, err := rt.login(st.Users[uid])
		if err != nil {
			return err
		}
		if _, err := rt.rpc.MMDelVers(sid, mid); err != nil {
			return errors.New("upload scratch cleanup failed")
		}
	}
	mids := make([]string, 0, len(plan.Containers))
	for mid := range plan.Containers {
		mids = append(mids, mid)
	}
	sort.Strings(mids)
	for i, mid := range mids {
		if err := rt.clearContentContainer(containerOwner(st.Users[plan.Containers[mid]], mid)); err != nil {
			return fmt.Errorf("container cleanup %d/%d failed: %w", i+1, len(mids), err)
		}
		fmt.Printf("Empty container verified: %d/%d\n", i+1, len(mids))
	}
	for _, u := range st.Users {
		if u.CatalogMID != "" {
			if err := rt.clearCatalogContent(u); err != nil {
				return err
			}
		}
	}
	// Covers are derived from the drives' content, so they go too: the current
	// cache directory and the one beside the state that older releases used.
	for _, path := range []string{filepath.Join(cfg.StateDir, "incoming"), filepath.Join(cfg.StateDir, "video-posters-v1"), coverCacheDir(cfg)} {
		if info, err := os.Lstat(path); err == nil && info.Mode()&os.ModeSymlink != 0 {
			return errors.New("refusing symlink content directory")
		} else if err != nil && !errors.Is(err, os.ErrNotExist) {
			return err
		}
		if err := os.RemoveAll(path); err != nil {
			return err
		}
	}
	for id, up := range st.LinkUploads {
		if up.SpoolDir != "" {
			if err := os.Remove(up.stagedPath(id)); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	for _, b := range st.LinkBatches {
		for id, job := range b.Files {
			if err := os.Remove(job.stagedPath(id)); err != nil && !errors.Is(err, os.ErrNotExist) {
				return err
			}
		}
	}
	st.LinkBatches = nil
	if err := atomicJSON(filepath.Join(cfg.StateDir, "uploads.json"), map[string]upload{}); err != nil {
		return err
	}
	st.Shares = nil
	st.LinkUploads = nil
	st.Deliveries = nil
	for _, u := range st.Users {
		for _, d := range u.Devices {
			if d != nil {
				d.BackupVersions = nil
			}
		}
	}
	st.Events = append(st.Events, event{At: plan.At, Actor: "node-operator", Action: "content.reset"})
	if err := atomicJSON(statePath, st); err != nil {
		return err
	}
	if err := os.Remove(marker); err != nil {
		return err
	}
	dir, err := os.Open(cfg.StateDir)
	if err != nil {
		return err
	}
	defer dir.Close()
	if err := dir.Sync(); err != nil {
		return err
	}
	fmt.Printf("Content reset complete: containers=%d shares=%d upload_records=%d; preserved users=%d device_pairings=%d\n", len(mids), len(plan.Shares), plan.Uploads, plan.Users, plan.Devices)
	return nil
}

func (rt *runtime) clearContentContainer(owner *user) error {
	sid, err := rt.login(owner)
	if err != nil {
		return err
	}
	root := workRoot(owner)
	parents, err := rt.rpc.FilesLs(sid, "/")
	if err != nil {
		return errors.New("node Files root unavailable")
	}
	for _, parent := range parents {
		if parent.Name != "lifedrive-work" {
			continue
		}
		exists, err := rt.childExists(sid, "/lifedrive-work", owner.DriveMID)
		if err != nil {
			return errors.New("content staging root unavailable")
		}
		if exists {
			// FilesRm is administrator-only on Leither ("5006: Run as
			// administrator" for a user session, V0.24.74), so the staging tree is
			// removed with the node's local CLI, as removeContentTree does.
			if err := rt.command("files", "rm", root, "--recursive=true", "--flush=true"); err != nil {
				return errors.New("content staging cleanup failed")
			}
		}
	}
	// Recreate the emptied staging root the way first setup does: a household
	// session cannot create it on Leithers with Files permissions, so the node CLI
	// creates it and grants write access to this account only.
	if err := rt.initializeProvisioningStage(sid, owner); err != nil {
		return err
	}
	// Delete history (including trash), then publish a single empty root.
	if _, err := rt.rpc.MMDelVers(sid, owner.DriveMID); err != nil {
		return errors.New("content version deletion failed")
	}
	if _, err := rt.commit(sid, owner); err != nil {
		return errors.New("empty content commit failed")
	}
	entries, err := rt.rpc.FilesLs(sid, mimeiURL(owner.DriveMID, "last", "/"))
	if err != nil || len(entries) != 0 {
		return errors.New("empty content readback failed")
	}
	versions, err := rt.containerVersions(sid, owner.DriveMID)
	if err != nil || len(versions) != 1 {
		return errors.New("historical content removal could not be verified")
	}
	return nil
}

// Read-only content inspection for operators. No names, paths, keys, handles,
// tokens or file bytes are returned. Safe while the service is running.
func inspectDriveContent(configPath string) error {
	raw, err := os.ReadFile(configPath)
	if err != nil {
		return err
	}
	var cfg config
	if err := json.Unmarshal(raw, &cfg); err != nil {
		return err
	}
	st, err := loadState(filepath.Join(cfg.StateDir, "state.json"), cfg.NodeID)
	if err != nil {
		return err
	}
	rt := newRuntime(cfg)
	live, err := rt.rpc.GetVar("", "hostid")
	if err != nil || fmt.Sprint(live) != cfg.NodeID {
		return errors.New("node identity mismatch")
	}
	s := &service{cfg: cfg, state: st, runtime: rt}
	devices := 0
	for _, u := range st.Users {
		devices += len(u.Devices)
		if _, err := os.Stat(filepath.Join(cfg.StateDir, "authorities", u.ID, "authority.key")); err != nil {
			return errors.New("existing authority unavailable")
		}
		sid, err := rt.login(u)
		if err != nil {
			return err
		}
		if u.CatalogMID != "" {
			h, err := rt.rpc.MMOpen(sid, u.CatalogMID, "last")
			if err != nil {
				return err
			}
			rows := 0
			err = catalogScan(rt, h, "objects", func(string, string) error { rows++; return nil })
			_ = rt.rpc.MMClose(h)
			if err != nil {
				return err
			}
			fmt.Printf("Catalog: objects=%d generation=%d\n", rows, u.ContentGeneration)
		}
		for index, mid := range append([]string{u.DriveMID}, s.backupContainers(u)...) {
			items, err := rt.rpc.FilesLs(sid, mimeiURL(mid, "last", "/"))
			if err != nil {
				return errors.New("content root unavailable")
			}
			versions, err := rt.containerVersions(sid, mid)
			if err != nil {
				return err
			}
			fmt.Printf("Container %d: root_entries=%d stored_versions=%d\n", index+1, len(items), len(versions))
		}
	}
	fmt.Printf("Preserved users=%d device_pairings=%d; shares=%d link_uploads=%d held_deliveries=%d\n", len(st.Users), devices, len(st.Shares), len(st.LinkUploads), len(st.Deliveries))
	return nil
}

// Idempotent removal under a service-owned namespace. Walk parents to prove
// absence; do not swallow a failed lookup as successful cleanup.
func (rt *runtime) removeContentTree(sid, target string) error {
	parts, err := splitCleanPath(target)
	if err != nil || len(parts) < 2 || (parts[0] != "lifedrive-unions" && parts[0] != "lifedrive-shares") {
		return errors.New("invalid content cleanup path")
	}
	dir := "/"
	for _, name := range parts {
		exists, err := rt.childExists(sid, dir, name)
		if err != nil {
			return errors.New("content cleanup lookup failed")
		}
		if !exists {
			return nil
		}
		dir = joinPath(dir, name)
	}
	if _, err := shareStagingParts(target); err != nil {
		return err
	}
	if err := rt.command("files", "rm", target, "--recursive=true", "--flush=true"); err != nil {
		return errors.New("content staging cleanup failed")
	}
	return nil
}
