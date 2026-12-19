package main

import (
	"errors"
	"sort"
	"strings"
	"time"
)

// A resumed staging entry already gives us its exact receipt ID. Read that
// committed row directly when the rest of the catalog is still cold.
func (rt *runtime) linkUploadHoldReceipt(u *user, id string) (map[string]any, error) {
	op := "hold:" + id
	uc := rt.userCatalog(u)
	uc.indexMu.RLock()
	if ix := uc.index; ix != nil {
		result, err := ix.receipt(op, "")
		uc.indexMu.RUnlock()
		return result, err
	}
	uc.indexMu.RUnlock()
	_, h, err := uc.openHandle(rt)
	if err != nil {
		return nil, err
	}
	defer rt.rpc.MMClose(h)
	receipt, err := rt.catalogReceiptRow(h, op)
	if err != nil || receipt.Expires < now() {
		return nil, err
	}
	if receipt.Fingerprint != "" {
		return nil, errors.New("operation ID reused with different input")
	}
	return receipt.result()
}

func (rt *runtime) catalogReceiptRow(h, id string) (catalogReceipt, error) {
	// Hget cannot safely decode a missing field in the Leither RPC binding.
	rows, err := rt.rpc.Hscan(h, "ops", id, "", 1, true)
	if err != nil || len(rows) == 0 || rows[0].Field != id {
		return catalogReceipt{}, err
	}
	return catalogDecodeReceipt(catalogString(rows[0].Value))
}

// Upload setup only needs this link's delivery history. Cold reads scan the
// relevant rows without loading the drive's object tree or reconciling refs.
func (rt *runtime) readLinkUploadHistory(u *user, token string, fn func(*catalogIndex) error) error {
	uc := rt.userCatalog(u)
	uc.indexMu.RLock()
	if ix := uc.index; ix != nil {
		err := fn(ix)
		uc.indexMu.RUnlock()
		return err
	}
	uc.indexMu.RUnlock()
	_, h, err := uc.openHandle(rt)
	if err != nil {
		return err
	}
	defer rt.rpc.MMClose(h)
	ix := &catalogIndex{receipts: map[string]catalogReceipt{}, deliveries: map[string]catalogDelivery{}}
	prefix := pendingRoot + "/" + token + "/"
	var legacyPaths []string
	err = catalogScanPrefix(rt, h, "ops", "hold:", func(id, raw string) error {
		receipt, err := catalogDecodeReceipt(raw)
		if err != nil || receipt.Expires < now() || receipt.Fingerprint != "" {
			return err
		}
		held, err := receipt.result()
		path := str(held, "pending_path")
		if err != nil || !strings.HasPrefix(path, prefix) {
			return err
		}
		ix.receipts[id] = receipt
		if str(held, "file_key") == "" {
			legacyPaths = append(legacyPaths, path)
		}
		return nil
	})
	if err != nil || len(ix.receipts) == 0 {
		return err
	}
	err = catalogScanPrefix(rt, h, "deliveries", prefix, func(path, raw string) error {
		d, err := decodeCatalogDelivery(path, raw)
		if err == nil {
			ix.deliveries[path] = d
		}
		return err
	})
	if err != nil {
		return err
	}
	for _, path := range legacyPaths {
		if _, held := ix.deliveries[path]; held {
			continue
		}
		id := "delivery:" + digest(path)
		receipt, err := rt.catalogReceiptRow(h, id)
		if err != nil {
			return err
		}
		if receipt.Expires >= now() {
			ix.receipts[id] = receipt
		}
	}
	return fn(ix)
}

// Upload-link deliveries are held as catalog records referencing their bytes
// until the owner accepts or discards them.
func (rt *runtime) catalogHoldUpload(u *user, share managedShare, id string, upload linkUpload) (string, error) {
	held, err := rt.linkUploadHoldReceipt(u, id)
	if err != nil {
		return "", err
	}
	if held != nil {
		return str(held, "pending_path"), nil
	}
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	cid, err := rt.linkUploadCID(sid, id, upload)
	if err != nil {
		return "", err
	}
	result, err := rt.catalogHoldCID(u, share.Token, id, upload, cid)
	if err != nil {
		return "", err
	}
	if upload.SpoolDir == "" {
		// The catalog now references the bytes; the scratch copy can go.
		_, _ = rt.rpc.MMDelVers(sid, upload.Scratch)
	}
	return str(result, "pending_path"), nil
}

func (rt *runtime) catalogHoldCID(u *user, token, id string, upload linkUpload, cid string) (map[string]any, error) {
	if !validSharedCID(cid) {
		return nil, errors.New("invalid received content")
	}
	stem, ext := upload.Name, ""
	if i := strings.LastIndex(stem, "."); i > 0 {
		stem, ext = stem[:i], stem[i:]
	}
	name := stem + "-" + id[:8] + ext
	if cleanName(name) == "" {
		name = id + "-file"
	}
	path := pendingRoot + "/" + token + "/" + name
	return rt.writeCatalog(u, "hold:"+id, "", func(tx *catalogTx) (map[string]any, error) {
		tx.putDelivery(catalogDelivery{Path: path, Token: token, CID: cid, Name: name, Size: upload.Size, Arrived: now(), Dir: upload.Dir, Original: upload.Name})
		return map[string]any{"pending_path": path, "file_key": upload.FileKey,
			"viewer_hash": upload.Viewer, "original": upload.Name, "dir": upload.Dir, "size": upload.Size}, nil
	})
}

func (rt *runtime) linkUploadCID(sid, id string, upload linkUpload) (string, error) {
	if upload.SpoolDir != "" {
		return rt.importStagedFile(sid, upload.stagedPath(id), upload.Size, time.Now().Add(importWait))
	}
	// The writer must be closed before backing up the isolated scratch file.
	_ = rt.rpc.MMClose(upload.Handle)
	h, err := rt.rpc.MMOpen(sid, upload.Scratch, "cur")
	if err != nil {
		return "", err
	}
	size, err := rt.rpc.MFGetSize(h)
	_ = rt.rpc.MMClose(h)
	if err != nil || size != upload.Size {
		return "", errors.New("incomplete delivery")
	}
	if _, err = rt.rpc.MMBackup(sid, upload.Scratch, "received file"); err != nil {
		return "", err
	}
	stat, err := rt.rpc.FilesStat(sid, mimeiURL(upload.Scratch, "last", "/"))
	if err != nil {
		return "", err
	}
	return statHash(stat), nil
}

func (rt *runtime) catalogDeliveryList(u *user, destinations map[string]string) ([]map[string]any, error) {
	out := []map[string]any{}
	err := rt.readCatalog(u, func(ix *catalogIndex) error {
		paths := make([]string, 0, len(ix.deliveries))
		for path := range ix.deliveries {
			paths = append(paths, path)
		}
		sort.Strings(paths)
		for _, path := range paths {
			d := ix.deliveries[path]
			// Shown as the sender named it, with its folder, so the owner sees what they are about to keep.
			shown := d.Name
			if d.Original != "" {
				shown = d.Original
			}
			if d.Dir != "" {
				shown = d.Dir + "/" + shown
			}
			out = append(out, map[string]any{"pending_path": d.Path, "path": d.Path, "object_id": d.Path, "display_name": shown,
				"kind": kindOf(d.Name, false, ""), "plaintext_size": d.Size, "token": d.Token,
				"destination": destinations[d.Token], "discard_at": d.Arrived + deliveryRetentionSeconds})
		}
		return nil
	})
	return out, err
}

// Reports handled=false when the path is not a catalog delivery, so the
// caller can clean up a delivery held by the legacy tree.
func (rt *runtime) catalogRejectDelivery(u *user, path string) (bool, error) {
	op := "discard:" + digest(path)
	known := false
	if err := rt.readCatalog(u, func(ix *catalogIndex) error {
		_, held := ix.deliveries[path]
		r, _ := ix.receipt(op, "")
		known = held || r != nil
		return nil
	}); err != nil || !known {
		return true, err
	}
	_, err := rt.writeCatalog(u, op, "", func(tx *catalogTx) (map[string]any, error) {
		d, ok := tx.ix.deliveries[path]
		if !ok {
			return nil, errors.New("pending delivery not found")
		}
		tx.deleteDelivery(d)
		return map[string]any{"discarded": true}, nil
	})
	return true, err
}

// Accepting attaches the delivered bytes to Files and drops the delivery in
// one transaction. A retry with the same delivery path returns the first
// result even after the delivery record is gone.
func (rt *runtime) catalogAcceptDelivery(u *user, path, destination, name string) (string, error) {
	op := "delivery:" + digest(path)
	var legacy *lsLink
	var held bool
	if err := rt.readCatalog(u, func(ix *catalogIndex) error {
		_, held = ix.deliveries[path]
		return nil
	}); err != nil {
		return "", err
	}
	if !held {
		// A delivery held by the legacy tree before this drive was upgraded.
		sid, err := rt.login(u)
		if err != nil {
			return "", err
		}
		if rows, err := rt.rpc.FilesLs(sid, mimeiURL(u.DriveMID, "last", parentPath(path))); err == nil {
			for _, row := range rows {
				if row.Name == baseName(path) {
					row := row
					legacy = &row
				}
			}
		}
	}
	result, err := rt.writeCatalog(u, op, "", func(tx *catalogTx) (map[string]any, error) {
		parent, err := catalogResolve(tx, "files", destination)
		if err != nil || parent.Kind != "folder" {
			return nil, errors.New("destination folder not found")
		}
		var cid string
		var size int64
		if d, ok := tx.ix.deliveries[path]; ok {
			cid, size = d.CID, d.Size
			if d.Dir != "" {
				// Rebuild the folder the file was sent in, under the folder the link names.
				destination = joinPath(destination, d.Dir)
				if parent, err = tx.ensureFolder("files", destination); err != nil {
					return nil, errors.New("destination folder not found")
				}
			}
			// Kept under the name it was sent with; only a clash in the folder numbers it.
			if d.Original != "" {
				name = d.Original
			}
			tx.deleteDelivery(d)
		} else if legacy != nil && !directoryLink(*legacy) && validSharedCID(legacy.Hash) {
			cid, size = legacy.Hash, int64(legacy.Size)
		} else {
			return nil, errors.New("pending delivery not found")
		}
		target := ""
		for attempt := 1; attempt <= maxNameAttempts; attempt++ {
			if candidate := numberedName(name, attempt); tx.child(parent.ID, candidate) == "" {
				target = joinPath(destination, candidate)
				break
			}
		}
		if target == "" {
			return nil, errors.New("destination has too many matching names")
		}
		o, err := tx.attach("files", target, parent.ID, cid, kindOf(name, false, ""), size, "")
		if err != nil {
			return nil, err
		}
		view, err := catalogView(tx, o)
		if err != nil {
			return nil, err
		}
		return map[string]any{"object": view, "path": target}, nil
	})
	if err != nil {
		return "", err
	}
	if legacy != nil {
		// The catalog now references the bytes; remove the legacy holding copy.
		owner := *u
		owner.CatalogMID = ""
		if err := rt.pendingReject(&owner, path); err != nil {
			return "", err
		}
	}
	return str(result, "path"), nil
}

// Recover by a server-owned hold receipt, never by an unrelated same-named
// file in the destination. Old receipts can be correlated with the atomic
// acceptance receipt, allowing pre-resume batches to be selected again.
func (rt *runtime) completedLinkFile(u *user, share *managedShare, viewer, key, dir, name string, size int64) (map[string]any, error) {
	var done map[string]any
	err := rt.readLinkUploadHistory(u, share.Token, func(ix *catalogIndex) error {
		prefix := pendingRoot + "/" + share.Token + "/"
		destination := share.Path
		if dir != "" {
			destination = joinPath(destination, dir)
		}
		expectedPath := joinPath(destination, name)
		for id := range ix.receipts {
			if !strings.HasPrefix(id, "hold:") {
				continue
			}
			held, err := ix.receipt(id, "")
			if err != nil || held == nil {
				continue
			}
			path := str(held, "pending_path")
			if !strings.HasPrefix(path, prefix) {
				continue
			}
			matched := false
			if previousKey := str(held, "file_key"); previousKey != "" {
				matched = previousKey == key && str(held, "viewer_hash") == digest(viewer) &&
					str(held, "original") == name && str(held, "dir") == dir && number(held["size"]) == size
			} else if d, exists := ix.deliveries[path]; exists {
				matched = d.Original == name && d.Dir == dir && d.Size == size
			} else if accepted, _ := ix.receipt("delivery:"+digest(path), ""); accepted != nil {
				object, _ := accepted["object"].(map[string]any)
				// This receipt proves this link delivered the exact relative path and
				// size, even if it was auto-accepted before resume keys existed.
				matched = str(object, "path") == expectedPath && number(object["plaintext_size"]) == size
			}
			if matched {
				done = linkStoredResult(share, name, size)
				_, waiting := ix.deliveries[path]
				done["held_for_owner"] = waiting
				return nil
			}
		}
		return nil
	})
	return done, err
}
