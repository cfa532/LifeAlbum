package main

import (
	"errors"
	"fmt"
	"log"
	"strings"
)

func catalogOperation(op string) bool {
	return op == "drive_open" || op == "drive_list" || op == "drive_search" || op == "trash_list" || op == "file_read" ||
		op == "file_get_info" || op == "video_poster" || op == "thumbnails" || op == "ipfs_pin" || op == "backup_copy_to_files" ||
		op == "folder_create" || strings.HasPrefix(op, "object_") || op == "trash_restore"
}

func catalogReadOperation(op string) bool {
	return op == "drive_open" || op == "drive_list" || op == "drive_search" || op == "trash_list" ||
		op == "file_read" || op == "file_get_info" || op == "video_poster" || op == "thumbnails"
}

// No tree is synthesized during ordinary reads or writes. Only an explicit
// folder share constructs a temporary directory of that selected subtree.
func (rt *runtime) catalogEntry(u *user, op string, v map[string]string) (map[string]any, error) {
	area := u.CatalogArea
	if area == "" {
		area = "files"
	}
	switch op {
	case "drive_open":
		var revision uint64
		err := rt.readCatalog(u, func(ix *catalogIndex) error { revision = ix.revision; return nil })
		return map[string]any{"drive_id": driveID, "drive_mid": u.DriveMID, "catalog_mid": u.CatalogMID, "storage_type": "database",
			"storage_model": "hybrid/v1", "catalog_revision": fmt.Sprint(revision)}, err
	case "drive_list", "drive_search", "trash_list":
		var result map[string]any
		err := rt.readCatalog(u, func(ix *catalogIndex) error {
			var e error
			switch op {
			case "drive_list":
				result, e = ix.list(area, v, u.DriveMID, u.CatalogMID)
			case "drive_search":
				result, e = ix.search(area, v)
			default:
				result, e = ix.trashList(area, v)
			}
			return e
		})
		return result, err
	case "thumbnails":
		return rt.thumbnailBatch(u, area, v)
	case "file_get_info", "file_read", "video_poster":
		path := v["path"]
		if path == "" {
			path = v["object_id"]
		}
		var o catalogObject
		var view map[string]any
		err := rt.readCatalog(u, func(ix *catalogIndex) error {
			var e error
			if o, e = catalogResolve(ix, area, path); e != nil || o.Kind == "folder" {
				return errors.New("lifedrive.file.not_found")
			}
			view, e = catalogView(ix, o)
			return e
		})
		if err != nil {
			return nil, err
		}
		if expected := v["content_id"]; expected != "" && o.CID != expected {
			return nil, errors.New("lifedrive.file.content_changed")
		}
		if op == "video_poster" {
			return rt.videoPoster(u, userCoverAsker(u), path, o.CID, o.Size)
		}
		view["supports_ranges"] = true
		if op == "file_get_info" {
			return view, nil
		}
		start := parseInt64(v["start"], 0)
		count := parseInt64(v["count"], maxReadChunk)
		if start < 0 || count <= 0 {
			return nil, errors.New("invalid range")
		}
		count = min(count, maxReadChunk, max(o.Size-start, 0))
		b := []byte{}
		if count > 0 {
			if b, err = rt.readContent(o.CID, start, count); err != nil {
				return nil, err
			}
		}
		view["bytes"] = b
		view["count"] = len(b)
		view["start"] = start
		view["eof"] = start+int64(len(b)) >= o.Size
		return view, nil
	case "ipfs_pin":
		cid := v["cid"]
		name := cleanName(v["name"])
		if !validSharedCID(cid) || name == "" {
			return nil, errors.New("invalid shared file")
		}
		sid, err := rt.login(u)
		if err != nil {
			return nil, err
		}
		stat, err := rt.rpc.FilesStat(sid, "ipfs/"+cid)
		if err != nil || statHash(stat) != cid {
			return nil, errors.New("shared file is not available on this node")
		}
		size := statSize(stat)
		path := "/" + name
		fingerprint := digest(op + "\x00" + cid + "\x00" + name)
		return rt.writeCatalog(u, v["operation_id"], fingerprint, func(tx *catalogTx) (map[string]any, error) {
			o, err := tx.attach("files", path, "", cid, kindOf(name, false, ""), size, "")
			if err != nil {
				return nil, err
			}
			view, err := catalogView(tx, o)
			if err != nil {
				return nil, err
			}
			return map[string]any{"object": view, "pinned": true, "cid": cid, "path": path, "storage_area": "files"}, nil
		})
	default:
		fingerprint := digest(op + "\x00" + area + "\x00" + catalogJSON(v))
		return rt.writeCatalog(u, v["operation_id"], fingerprint, func(tx *catalogTx) (map[string]any, error) {
			return tx.mutate(area, op, v, u.DriveMID)
		})
	}
}

// catalogSnapshot builds a temporary directory of one selected folder for an
// explicit share, or returns a file's CID. The catalog lock is not held while
// Leither copies content.
func (rt *runtime) catalogSnapshot(u *user, path string) (string, bool, func(), error) {
	cleanup := func() {}
	area := u.CatalogArea
	if area == "" {
		area = "files"
	}
	type entry struct{ path, cid string }
	var root catalogObject
	entries := []entry{}
	err := rt.readCatalog(u, func(ix *catalogIndex) error {
		var err error
		if root, err = catalogResolve(ix, area, path); err != nil || root.Kind != "folder" {
			return err
		}
		type work struct {
			id, path string
		}
		queue := []work{{root.ID, ""}}
		for len(queue) > 0 {
			item := queue[0]
			queue = queue[1:]
			for _, id := range ix.childIDs(item.id) {
				if len(entries) >= 100000 {
					return errors.New("folder snapshot exceeds operation limit")
				}
				child := ix.objects[id]
				p := item.path + "/" + child.Name
				entries = append(entries, entry{p, child.CID})
				if child.Kind == "folder" {
					queue = append(queue, work{child.ID, p})
				}
			}
		}
		return nil
	})
	if err != nil {
		return "", false, cleanup, err
	}
	if root.Kind != "folder" {
		return root.CID, false, cleanup, nil
	}
	sid, err := rt.login(u)
	if err != nil {
		return "", true, cleanup, err
	}
	stage := "/lifedrive-unions/" + u.ID + "/" + randomID()
	cleanup = func() { _ = rt.removeContentTree(sid, stage) }
	if err = rt.ensureShareDirectory(sid, stage); err != nil {
		return "", true, cleanup, err
	}
	for _, e := range entries {
		if e.cid == "" {
			err = rt.ensureShareDirectory(sid, stage+e.path)
		} else {
			err = rt.copyShareContent(e.cid, stage+e.path)
		}
		if err != nil {
			return "", true, cleanup, err
		}
	}
	cid, err := rt.flushShareDirectory(sid, stage)
	return cid, true, cleanup, err
}

// ensureCatalog is called with s.mu held. A user without a catalog is
// migrated once, in the background: requests fail with a retryable error
// meanwhile instead of holding a client connection open for the migration.
func (s *service) ensureCatalog(u *user) error {
	if u.CatalogMID != "" {
		return nil
	}
	if s.fatal || u.State != "active" {
		return errors.New("user is not writable")
	}
	if s.migrating == nil {
		s.migrating = map[string]bool{}
	}
	if !s.migrating[u.ID] {
		s.migrating[u.ID] = true
		go s.migrateUser(u.ID)
	}
	return errCatalogMigrating
}

func (s *service) migrateUser(uid string) {
	s.mu.Lock()
	u := s.state.Users[uid]
	if u == nil || u.CatalogMID != "" || s.fatal {
		delete(s.migrating, uid)
		s.mu.Unlock()
		return
	}
	// Persist the reader requirement before the new format exists anywhere.
	if s.state.Version < catalogStateVersion {
		s.state.Version = catalogStateVersion
		if err := s.save(); err != nil {
			delete(s.migrating, uid)
			s.mu.Unlock()
			return
		}
	}
	owner := *u
	owner.Devices = nil
	sources := s.backupContainers(u)
	s.mu.Unlock()
	mid, err := s.runtime.migrateCatalog(&owner, sources)
	s.mu.Lock()
	defer s.mu.Unlock()
	delete(s.migrating, uid)
	if err != nil {
		// No names, paths or credentials in the log.
		log.Printf("LifeDrive catalog migration failed; will retry on next use error=%q", err.Error())
		return
	}
	if u = s.state.Users[uid]; u == nil {
		return
	}
	u.CatalogMID = mid
	if err := s.save(); err != nil {
		log.Printf("LifeDrive catalog migration could not be recorded")
		return
	}
	log.Printf("LifeDrive catalog migration complete")
	s.wakeCommits()
}

// migrateCatalog imports the legacy Files tree and the union of the legacy
// backup containers. It commits in bounded transactions, backs the catalog up
// once at the end, and only then returns the catalog as authoritative. A retry
// after an interruption re-walks the sources: objects already imported are
// recognised by path (and trash roots by original path), so nothing doubles.
// Legacy sources are never modified.
func (rt *runtime) migrateCatalog(u *user, backups []string) (string, error) {
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, "lifedrive.catalog/v1", "catalog:"+u.ID, databaseType, rt.cfg.PrivateRight)
	if err != nil || !validMID(mid) {
		return "", errors.New("catalog creation failed")
	}
	right, err := rt.rpc.MMGetRight(sid, mid, "")
	if err != nil || right != rt.cfg.PrivateRight {
		return "", errors.New("catalog rights verification failed")
	}
	u.CatalogMID = mid
	uc := rt.userCatalog(u)
	if err = rt.importLegacy(uc, u, backups); err != nil {
		return "", err
	}
	if _, err = rt.publishCatalog(uc); err != nil {
		return "", err
	}
	// Keep the existing user root as the discovery anchor for other nodes.
	if u.RootMID != "" {
		if _, err = rt.rpc.MMAddRef(sid, u.RootMID, mid); err != nil {
			return "", err
		}
		if _, err = rt.rpc.MMBackup(sid, u.RootMID, "LifeDrive catalog reference"); err != nil {
			return "", err
		}
	}
	return mid, nil
}

// A migration commits in bounded transactions; m.tx is the open one.
type catalogMigration struct {
	rt     *runtime
	uc     *userCatalog
	sid, h string
	tx     *catalogTx
	budget int
}

func (m *catalogMigration) flush(force bool) error {
	if m.tx.rows() == 0 || (!force && m.tx.rows() < catalogChunkRows) {
		return nil
	}
	if err := m.rt.commitCatalog(m.uc, m.sid, m.h, m.tx); err != nil {
		return err
	}
	m.tx = newCatalogTx(m.uc.current())
	return nil
}

// importLink adds one legacy entry beneath parent unless the same name is
// already there. Folders are walked; files with the same name must carry the
// same content (the same path in two backup containers is one file).
func (m *catalogMigration) importLink(parent catalogObject, link lsLink) error {
	if m.budget--; m.budget < 0 {
		return errors.New("catalog migration exceeds one million entries")
	}
	if cleanName(link.Name) != link.Name {
		return errors.New("invalid legacy name")
	}
	folder := directoryLink(link)
	var o catalogObject
	if existing := m.tx.child(parent.ID, link.Name); existing != "" {
		var err error
		if o, err = m.tx.object(existing); err != nil {
			return err
		}
		if (o.Kind == "folder") != folder || (!folder && o.CID != link.Hash) {
			return errors.New("conflicting legacy paths need resolution before migration")
		}
	} else {
		o = catalogObject{ID: m.tx.newID(), Parent: parent.ID, Area: parent.Area, Name: link.Name, Kind: kindOf(link.Name, folder, "")}
		if !folder {
			o.CID, o.Size = link.Hash, int64(link.Size)
		}
		m.tx.store(o, nil)
	}
	if err := m.flush(false); err != nil {
		return err
	}
	if folder {
		return m.importDirectory(o, "ipfs/"+link.Hash)
	}
	return nil
}

func (m *catalogMigration) importDirectory(parent catalogObject, source string) error {
	links, err := m.rt.rpc.FilesLs(m.sid, source)
	if err != nil {
		return err
	}
	for _, link := range links {
		if err := m.importLink(parent, link); err != nil {
			return err
		}
	}
	return nil
}

func (rt *runtime) importLegacy(uc *userCatalog, u *user, backups []string) error {
	uc.writeMu.Lock()
	defer uc.writeMu.Unlock()
	sid, h, err := uc.open(rt)
	if err != nil {
		return err
	}
	defer rt.rpc.MMClose(h)
	if uc.current().migrated {
		return nil
	}
	m := &catalogMigration{rt: rt, uc: uc, sid: sid, h: h, tx: newCatalogTx(uc.current()), budget: 1000000}
	type source struct{ area, mid string }
	sources := []source{{"files", u.DriveMID}}
	for _, mid := range backups {
		sources = append(sources, source{"backups", mid})
	}
	type trashed struct {
		area string
		link lsLink
	}
	trash := []trashed{}
	for _, src := range sources {
		links, err := rt.rpc.FilesLs(sid, mimeiURL(src.mid, "last", "/"))
		if err != nil {
			return err
		}
		root, _ := m.tx.object(catalogRoot(src.area))
		for _, link := range links {
			if link.Name == ".lifedrive-trash" {
				inner, err := rt.rpc.FilesLs(sid, "ipfs/"+link.Hash)
				if err != nil {
					return err
				}
				for _, t := range inner {
					trash = append(trash, trashed{src.area, t})
				}
				continue
			}
			if reservedRootName(link.Name) {
				continue // held upload-link deliveries stay in the legacy tree
			}
			if err := m.importLink(root, link); err != nil {
				return err
			}
		}
	}
	// Trash is imported after every live tree, so a trash root can rejoin its
	// original folder when that folder still exists. Otherwise it is kept
	// detached, restorable only to a chosen folder, as the legacy drive
	// required. A retry finds an imported root by its original path.
	roots := map[string]string{}
	for id, o := range m.tx.ix.objects {
		if o.Trash {
			roots[o.Area+"\x00"+o.OriginalPath] = id
		}
	}
	for _, t := range trash {
		original, err := percentDecode(t.link.Name)
		if err != nil {
			return err
		}
		if _, err = normalizeObjectPath(original); err != nil {
			return err
		}
		folder := directoryLink(t.link)
		key := t.area + "\x00" + original
		var o catalogObject
		if id := roots[key]; id != "" {
			if o, err = m.tx.object(id); err != nil {
				return err
			}
		} else {
			parentID := ""
			if parent, err := catalogResolve(m.tx, t.area, parentPath(original)); err == nil && parent.Kind == "folder" {
				parentID = parent.ID
			}
			o = catalogObject{ID: m.tx.newID(), Parent: parentID, Area: t.area, Name: baseName(original),
				Kind: kindOf(baseName(original), folder, ""), Trash: true, OriginalPath: original}
			if !folder {
				o.CID, o.Size = t.link.Hash, int64(t.link.Size)
			}
			m.tx.store(o, nil)
			roots[key] = o.ID
		}
		if folder {
			if err := m.importDirectory(o, "ipfs/"+t.link.Hash); err != nil {
				return err
			}
		}
		if err := m.flush(false); err != nil {
			return err
		}
	}
	m.tx.migrated = true
	return m.flush(true)
}
