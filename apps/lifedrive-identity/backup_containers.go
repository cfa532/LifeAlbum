package main

import (
	"errors"
	"fmt"
	"sort"
	"strings"
	"time"
)

// One backup container per device.
//
// Every MFSetCid pins the whole committed tree, so a single backup container
// shared by all of a user's devices made each device's commit cost grow with
// every other device's data. Each device now commits to its own File-type
// MiMei. The shared container every device used before stays readable as the
// legacy archive and is never migrated.
//
// Clients are unchanged: the "backups" storage area is the union of the
// user's containers. A device's folder keeps its path ("/Phone sync <id>/…")
// inside its own container, so a path names the same object wherever it is
// stored. Reads and edits of an existing object go to the container holding
// it; listings merge all of them.
//
// A user MiMei references the Files, Identity and backup containers.
// References are MiMei IDs, which do not change when a child commits, so
// committing a device's backups costs the user MiMei nothing, and one
// synchronization of the user MiMei carries its direct children. See
// docs/LIFEDRIVE_BACKUP_STORAGE_PLAN.md.
const (
	deviceBackupExt = "lifedrive.device-backups/v1"
	userRootExt     = "lifedrive.user-root/v1"
	// Old versions keep their trees pinned until deleted, so deleted backups
	// would never release space without a limit.
	deviceBackupVersionsKept = 10
	// Every read resolves its container, once per ranged chunk and once per
	// cover in a folder of thousands, and each resolution lists the parent
	// folder in every container (up to a second for a large one). Listings are
	// cached per folder, so one listing answers every file in it. A stale
	// listing after a move or trash only makes a read of the old path fail; a
	// name missing from every cached listing is looked up afresh.
	backupListingTTL = 30 * time.Second
)

type cachedListing struct {
	names   map[string]bool
	expires time.Time
}

// backupContainers lists the MiMei holding a user's backups: each device's
// own container in device-ID order, containers of forgotten devices, then the
// legacy shared container. Caller holds s.mu.
func (s *service) backupContainers(u *user) []string {
	ids := []string{}
	for id, d := range u.Devices {
		if d != nil && validMID(d.BackupMID) {
			ids = append(ids, id)
		}
	}
	sort.Strings(ids)
	mids := []string{}
	for _, id := range ids {
		mids = append(mids, u.Devices[id].BackupMID)
	}
	mids = append(mids, u.RetiredBackupMIDs...)
	if u.BackupMID != "" {
		mids = append(mids, u.BackupMID)
	}
	return mids
}

// containerOwner is the authority view storageUser returns, aimed at one
// container. All of a user's containers share the user's authority.
func containerOwner(u *user, mid string) *user {
	owner := *u
	owner.Devices = nil
	owner.DriveMID = mid
	return &owner
}

// backupRequestPath is the path that locates an operation's container: the
// existing object it reads or changes, or the parent it creates in.
func backupRequestPath(op string, values map[string]string) string {
	switch op {
	case "file_get_info", "file_read", "video_poster", "object_trash":
		if values["path"] != "" {
			return values["path"]
		}
		return values["object_id"]
	case "object_move", "object_copy":
		return values["source_path"]
	case "trash_restore", "object_purge":
		return values["trash_path"]
	case "folder_create":
		return values["parent_path"]
	}
	return ""
}

// resolveBackupOwner returns the owner view for the container holding path.
// A path no container holds belongs to the device whose top-level sync folder
// it is under, otherwise to the legacy container. Caller holds s.mu, which is
// released across the Leither lookups, so callers must recheck authority.
func (s *service) resolveBackupOwner(u *user, path string) (*user, error) {
	mids := s.backupContainers(u)
	if len(mids) == 0 {
		return nil, errors.New("storage area unavailable; update the node")
	}
	fallback := mids[len(mids)-1]
	if len(mids) == 1 || path == "" || path == "/" {
		return containerOwner(u, fallback), nil
	}
	top := "/" + strings.SplitN(strings.TrimPrefix(path, "/"), "/", 2)[0]
	for _, d := range u.Devices {
		if d != nil && validMID(d.BackupMID) && d.SyncRoot == top {
			fallback = d.BackupMID
		}
	}
	snapshot := containerOwner(u, fallback)
	s.mu.Unlock()
	holding, err := s.runtime.containersHolding(snapshot, mids, path)
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if len(holding) == 0 {
		return containerOwner(u, fallback), nil
	}
	return containerOwner(u, holding[0]), nil
}

// containersHolding returns, in order, the containers whose last version
// holds path. It lists each parent directory; FilesStat on a directory walks
// its whole subtree.
func (rt *runtime) containersHolding(u *user, mids []string, path string) ([]string, error) {
	if path == "/" {
		return mids, nil
	}
	sid, err := rt.login(u)
	if err != nil {
		return nil, err
	}
	find := func(fresh bool) []string {
		holding := []string{}
		for _, mid := range mids {
			if rt.folderNames(sid, mid, parentPath(path), fresh)[baseName(path)] {
				holding = append(holding, mid)
			}
		}
		return holding
	}
	if holding := find(false); len(holding) > 0 {
		return holding, nil
	}
	return find(true), nil
}

// folderNames lists the entries of dir in mid's last version, from the
// listing cache unless fresh is set or the cached listing has expired.
func (rt *runtime) folderNames(sid, mid, dir string, fresh bool) map[string]bool {
	key := mid + "\x00" + dir
	rt.listingsMu.Lock()
	cached, ok := rt.listings[key]
	rt.listingsMu.Unlock()
	if ok && !fresh && time.Now().Before(cached.expires) {
		return cached.names
	}
	// Most containers do not hold a given folder, and listing it there fails.
	// A failure is cached as an empty folder like any listing; a name found in
	// no container is looked up afresh, which retries a transient failure.
	links, _ := rt.rpc.FilesLs(sid, mimeiURL(mid, "last", dir))
	names := make(map[string]bool, len(links))
	for _, link := range links {
		names[link.Name] = true
	}
	rt.listingsMu.Lock()
	if rt.listings == nil || len(rt.listings) > 256 {
		rt.listings = map[string]cachedListing{}
	}
	rt.listings[key] = cachedListing{names: names, expires: time.Now().Add(backupListingTTL)}
	rt.listingsMu.Unlock()
	return names
}

// listBackupContainers answers drive_list or trash_list for the union of a
// user's backup containers. A drive_list below the root asks only the
// containers holding that folder, so any failure it reports is real and marks
// the merged result truncated rather than silently incomplete. Caller holds
// s.mu, released across Leither calls.
func (s *service) listBackupContainers(u *user, op string, values map[string]string) (map[string]any, error) {
	mids := s.backupContainers(u)
	snapshot := containerOwner(u, mids[len(mids)-1])
	s.mu.Unlock()
	defer s.mu.Lock()
	if op == "drive_list" {
		root, err := normalizeDirectory(values["path"])
		if err != nil {
			return nil, errors.New("lifedrive.drive.list_failed")
		}
		if mids, err = s.runtime.containersHolding(snapshot, mids, root); err != nil {
			return nil, err
		}
		if len(mids) == 0 {
			return nil, errors.New("lifedrive.drive.list_failed")
		}
	}
	var merged map[string]any
	var firstErr error
	failed := false
	seen := map[string]bool{}
	objects := []map[string]any{}
	for _, mid := range mids {
		result, err := s.runtime.entry(containerOwner(snapshot, mid), op, values, nil)
		if err != nil {
			failed = true
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		if merged == nil {
			merged = result
		}
		if result["truncated"] == true {
			merged["truncated"] = true
		}
		listed, _ := result["objects"].([]map[string]any)
		for _, object := range listed {
			key := str(object, "path")
			if op == "trash_list" {
				key = str(object, "trash_path")
			}
			if seen[key] {
				continue
			}
			if len(objects) >= maxItems {
				merged["truncated"] = true
				break
			}
			seen[key] = true
			objects = append(objects, object)
		}
	}
	if merged == nil {
		return nil, firstErr
	}
	if failed {
		merged["truncated"] = true
	}
	merged["objects"] = objects
	return merged, nil
}

// ensureDeviceContainer returns the device's backup container, creating it
// and referencing it from the user MiMei on first use. Caller holds s.mu,
// released across Leither calls.
func (s *service) ensureDeviceContainer(u *user, deviceID string) (string, error) {
	d := u.Devices[deviceID]
	if d == nil {
		return "", errors.New("device not enrolled")
	}
	if validMID(d.BackupMID) {
		return d.BackupMID, nil
	}
	snapshot := containerOwner(u, u.DriveMID)
	children := append([]string{u.DriveMID, u.IdentityMID}, s.backupContainers(u)...)
	s.mu.Unlock()
	mid, err := s.runtime.provisionDeviceBackup(snapshot, deviceID)
	root := ""
	if err == nil {
		root, err = s.runtime.referenceContainers(snapshot, append(children, mid))
	}
	s.mu.Lock()
	if err != nil {
		return "", err
	}
	if d = u.Devices[deviceID]; d == nil {
		return "", errors.New("device not enrolled")
	}
	d.BackupMID = mid
	u.RootMID = root
	if err := s.save(); err != nil {
		return "", err
	}
	return mid, nil
}

// provisionDeviceBackup creates (or resolves, deterministically) a device's
// private backup container and commits its empty tree.
func (rt *runtime) provisionDeviceBackup(u *user, deviceID string) (string, error) {
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, deviceBackupExt, "device-backups:"+deviceID, fileType, rt.cfg.PrivateRight)
	if err != nil {
		return "", fmt.Errorf("device backup container creation failed: %v", err)
	}
	if !validMID(mid) || mid == u.DriveMID || mid == u.BackupMID || mid == u.IdentityMID {
		return "", errors.New("device backup container creation returned an unusable MiMei")
	}
	right, err := rt.rpc.MMGetRight(sid, mid, "")
	if err != nil || right != rt.cfg.PrivateRight {
		return "", errors.New("device backup container rights could not be verified")
	}
	if err := rt.verifyPrivateRPC(mid, "cur"); err != nil {
		return "", err
	}
	if err := rt.initializeContainer(sid, containerOwner(u, mid)); err != nil {
		return "", err
	}
	if err := rt.verifyPrivateRPC(mid, "last"); err != nil {
		return "", err
	}
	return mid, nil
}

// referenceContainers creates (or resolves) the user MiMei, adds a reference
// to each container and commits the references. A references-only commit is
// cheap however large the containers are.
func (rt *runtime) referenceContainers(u *user, children []string) (string, error) {
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	root, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, userRootExt, "user-root:"+u.ID, databaseType, rt.cfg.PrivateRight)
	if err != nil || !validMID(root) {
		return "", fmt.Errorf("user container creation failed: %v", err)
	}
	right, err := rt.rpc.MMGetRight(sid, root, "")
	if err != nil || right != rt.cfg.PrivateRight {
		return "", errors.New("user container rights could not be verified")
	}
	refs := []string{}
	for _, mid := range children {
		if validMID(mid) {
			refs = append(refs, mid)
		}
	}
	// A database MiMei with nothing written has no cur for MMBackup to commit
	// ("not exist"). Record the container list, which also makes the
	// references readable without MMGetRef.
	handle, err := rt.rpc.MMOpen(sid, root, "cur")
	if err != nil || handle == "" {
		return "", errors.New("user container unavailable")
	}
	err = rt.rpc.Set(handle, "containers", strings.Join(refs, ","))
	_ = rt.rpc.MMClose(handle)
	if err != nil {
		return "", fmt.Errorf("user container write failed: %v", err)
	}
	if _, err := rt.rpc.MMAddRef(sid, root, refs...); err != nil {
		return "", fmt.Errorf("user container references failed: %v", err)
	}
	if _, err := rt.rpc.MMBackup(sid, root, "containers"); err != nil {
		return "", fmt.Errorf("user container commit failed: %v", err)
	}
	return root, nil
}

// retainDeviceVersions records a committed version of a device container and
// deletes versions beyond deviceBackupVersionsKept. Caller holds s.mu,
// released across the deletion.
func (s *service) retainDeviceVersions(u *user, deviceID, mid, version string) {
	d := u.Devices[deviceID]
	if d == nil || d.BackupMID != mid || version == "" {
		return
	}
	d.BackupVersions = append(d.BackupVersions, version)
	excess := len(d.BackupVersions) - deviceBackupVersionsKept
	if excess <= 0 {
		_ = s.save()
		return
	}
	old := append([]string{}, d.BackupVersions[:excess]...)
	snapshot := containerOwner(u, mid)
	s.mu.Unlock()
	err := s.runtime.deleteVersions(snapshot, mid, old)
	s.mu.Lock()
	if d = u.Devices[deviceID]; d == nil {
		return
	}
	if err == nil {
		// Trim only what was deleted; versions recorded meanwhile stay.
		d.BackupVersions = d.BackupVersions[len(old):]
	}
	_ = s.save()
}

func (rt *runtime) deleteVersions(u *user, mid string, versions []string) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	_, err = rt.rpc.MMDelVers(sid, mid, versions...)
	return err
}

// backupMutationAll applies object_trash, trash_restore or object_purge to
// every backup container holding the path, each under its own drive gate. It
// reports the last container's result and fails if any container fails, after
// attempting all of them. Caller holds s.mu, released across Leither calls.
func (s *service) backupMutationAll(u *user, d *device, op string, values map[string]string) (map[string]any, error) {
	path := backupRequestPath(op, values)
	if path == "" {
		return nil, errors.New("invalid file path")
	}
	if s.stagedMutationPending(u.ID, "backups", request{Op: op, Values: values}) {
		return nil, errors.New("This backup is being prepared on your node. Try again shortly.")
	}
	mids := s.backupContainers(u)
	snapshot := containerOwner(u, mids[len(mids)-1])
	s.mu.Unlock()
	holding, err := s.runtime.containersHolding(snapshot, mids, path)
	s.mu.Lock()
	if err != nil {
		return nil, err
	}
	if len(holding) == 0 {
		return nil, errors.New("lifedrive.file.not_found")
	}
	var result map[string]any
	var firstErr error
	for _, mid := range holding {
		unlock := s.lockDrive(mid)
		if s.fatal || u.State != "active" || !active(d) {
			unlock()
			return nil, errors.New("device access revoked or not enrolled")
		}
		s.mu.Unlock()
		part, err := s.runtime.entry(containerOwner(snapshot, mid), op, values, nil)
		s.mu.Lock()
		unlock()
		if err != nil {
			if firstErr == nil {
				firstErr = err
			}
			continue
		}
		result = part
	}
	if firstErr != nil {
		return nil, firstErr
	}
	result["storage_area"] = "backups"
	return result, nil
}
