package main

import (
	"errors"
	"os"
	"path/filepath"
	"sort"
	"strconv"
	"time"
)

// A pending change set over the committed index. Nothing reaches the index or
// the database until commitCatalog succeeds.
type catalogTx struct {
	ix       *catalogIndex
	rev      uint64
	next     uint64
	migrated bool
	objects  map[string]*catalogObject // changed objects; nil means removed
	children map[string]map[string]string
	delta    map[string]int // CID -> reference change
	delivery map[string]*catalogDelivery
	receipts map[string]*catalogReceipt
}

func newCatalogTx(ix *catalogIndex) *catalogTx {
	return &catalogTx{ix: ix, rev: ix.revision + 1, next: ix.next, migrated: ix.migrated,
		objects: map[string]*catalogObject{}, children: map[string]map[string]string{}, delta: map[string]int{},
		delivery: map[string]*catalogDelivery{}, receipts: map[string]*catalogReceipt{}}
}

func (tx *catalogTx) rows() int { return len(tx.objects) + len(tx.delivery) + len(tx.receipts) }

func (tx *catalogTx) object(id string) (catalogObject, error) {
	if o, changed := tx.objects[id]; changed {
		if o == nil {
			return catalogObject{}, errors.New("lifedrive.file.not_found")
		}
		return *o, nil
	}
	return tx.ix.object(id)
}

func (tx *catalogTx) child(parent, name string) string {
	if id, changed := tx.children[parent][name]; changed {
		return id
	}
	return tx.ix.child(parent, name)
}

func (tx *catalogTx) childIDs(parent string) []string {
	names := map[string]string{}
	for name, id := range tx.ix.children[parent] {
		names[name] = id
	}
	for name, id := range tx.children[parent] {
		if id == "" {
			delete(names, name)
		} else {
			names[name] = id
		}
	}
	return sortedChildIDs(names)
}

func (tx *catalogTx) setChild(parent, name, id string) {
	names := tx.children[parent]
	if names == nil {
		names = map[string]string{}
		tx.children[parent] = names
	}
	names[name] = id
}

func (tx *catalogTx) newID() string {
	tx.next++
	return "n" + strconv.FormatUint(tx.next, 36)
}

// store writes o, replacing previous (nil for a new object). The caller has
// already checked the sibling name is free.
func (tx *catalogTx) store(o catalogObject, previous *catalogObject) {
	if previous != nil {
		if !previous.Trash {
			tx.setChild(previous.Parent, previous.Name, "")
		}
		if previous.CID != "" {
			tx.delta[previous.CID]--
		}
	}
	o.Revision = tx.rev
	o.Modified = now()
	if o.Created == 0 {
		o.Created = o.Modified
	}
	if !o.Trash {
		tx.setChild(o.Parent, o.Name, o.ID)
	}
	if o.CID != "" {
		tx.delta[o.CID]++
	}
	tx.objects[o.ID] = &o
}

func (tx *catalogTx) remove(o catalogObject) {
	if !o.Trash {
		tx.setChild(o.Parent, o.Name, "")
	}
	if o.CID != "" {
		tx.delta[o.CID]--
	}
	tx.objects[o.ID] = nil
}

func (tx *catalogTx) putDelivery(d catalogDelivery) {
	tx.delivery[d.Path] = &d
	tx.delta[d.CID]++
}

func (tx *catalogTx) deleteDelivery(d catalogDelivery) {
	tx.delivery[d.Path] = nil
	tx.delta[d.CID]--
}

func (tx *catalogTx) ensureFolder(area, path string) (catalogObject, error) {
	parts, err := splitCleanPath(path)
	if err != nil {
		return catalogObject{}, err
	}
	o, _ := tx.object(catalogRoot(area))
	for _, name := range parts {
		if id := tx.child(o.ID, name); id != "" {
			if o, err = tx.object(id); err != nil || o.Kind != "folder" {
				return o, errors.New("destination is not a folder")
			}
			continue
		}
		o = catalogObject{ID: tx.newID(), Parent: o.ID, Area: area, Name: name, Kind: "folder"}
		tx.store(o, nil)
	}
	return o, nil
}

// Caller holds uc.writeMu and has opened sid/h with uc.open. The receipt, if
// any, is committed in the same database transaction as the change set.
func (rt *runtime) commitCatalog(uc *userCatalog, sid, h string, tx *catalogTx) error {
	ix := tx.ix
	mid := uc.owner.CatalogMID
	adds, dels := map[string]int{}, map[string]int{}
	touched := []string{}
	for cid, d := range tx.delta {
		switch {
		case d > 0:
			adds[cid] = d
		case d < 0:
			if ix.counts[cid]+d < 0 {
				return errors.New("catalog reference count would become negative")
			}
			dels[cid] = -d
		default:
			continue
		}
		touched = append(touched, cid)
	}
	sort.Strings(touched)
	journal := rt.refJournalPath(uc.owner.ID)
	if len(touched) > 0 {
		if err := os.MkdirAll(filepath.Dir(journal), 0700); err != nil {
			return err
		}
		if err := atomicJSON(journal, catalogRefJournal{CatalogMID: mid, CIDs: touched}); err != nil {
			return err
		}
	}
	// Retain new content before any row can name it.
	for cid, n := range adds {
		if err := rt.adjustCatalogRef(sid, mid, cid, n); err != nil {
			uc.invalidate()
			return err
		}
	}
	if err := rt.rpc.Begin(h, 120); err != nil {
		uc.invalidate()
		return err
	}
	if err := rt.writeCatalogRows(h, tx); err != nil {
		_ = rt.rpc.Rollback(h)
		uc.invalidate()
		return err
	}
	if err := rt.rpc.Commit(h); err != nil {
		// Committed or not is unknown; reload the rows and reconcile.
		uc.invalidate()
		return err
	}
	uc.indexMu.Lock()
	tx.apply()
	uc.indexMu.Unlock()
	// Release content only after no committed row names it.
	for cid, n := range dels {
		if err := rt.adjustCatalogRef(sid, mid, cid, -n); err != nil {
			uc.invalidate() // the journal reconciles on reload
			uc.markDirty()
			return nil
		}
	}
	if len(touched) > 0 {
		if err := os.Remove(journal); err != nil {
			uc.invalidate()
		}
	}
	uc.markDirty()
	return nil
}

func (rt *runtime) writeCatalogRows(h string, tx *catalogTx) error {
	for id, o := range tx.objects {
		var err error
		if o == nil {
			_, err = rt.rpc.Hdel(h, "objects", id)
		} else {
			_, err = rt.rpc.Hset(h, "objects", id, catalogEncodeObject(*o))
		}
		if err != nil {
			return err
		}
	}
	for path, d := range tx.delivery {
		var err error
		if d == nil {
			_, err = rt.rpc.Hdel(h, "deliveries", path)
		} else {
			_, err = rt.rpc.Hset(h, "deliveries", path, catalogJSON(d))
		}
		if err != nil {
			return err
		}
	}
	for id, r := range tx.receipts {
		var err error
		if r == nil {
			_, err = rt.rpc.Hdel(h, "ops", id)
		} else {
			_, err = rt.rpc.Hset(h, "ops", id, catalogEncodeReceipt(*r))
		}
		if err != nil {
			return err
		}
	}
	if tx.next != tx.ix.next {
		if _, err := rt.rpc.Hset(h, "meta", "next", strconv.FormatUint(tx.next, 36)); err != nil {
			return err
		}
	}
	if tx.migrated && !tx.ix.migrated {
		if _, err := rt.rpc.Hset(h, "meta", "migrated", "1"); err != nil {
			return err
		}
	}
	// Housekeeping (expired receipts only) does not change what clients see.
	if len(tx.objects)+len(tx.delivery) > 0 || tx.hasNewReceipt() {
		if _, err := rt.rpc.Hset(h, "meta", "revision", strconv.FormatUint(tx.rev, 36)); err != nil {
			return err
		}
	}
	return nil
}

func (tx *catalogTx) hasNewReceipt() bool {
	for _, r := range tx.receipts {
		if r != nil {
			return true
		}
	}
	return false
}

// Caller holds uc.indexMu for writing.
func (tx *catalogTx) apply() {
	ix := tx.ix
	for id := range tx.objects {
		if old := ix.objects[id]; old != nil {
			ix.areaRevision[old.Area] = tx.rev
			ix.remove(old)
		}
	}
	for _, o := range tx.objects {
		if o != nil {
			ix.areaRevision[o.Area] = tx.rev
			ix.add(o)
		}
	}
	for path, d := range tx.delivery {
		if old, ok := ix.deliveries[path]; ok {
			if ix.counts[old.CID]--; ix.counts[old.CID] <= 0 {
				delete(ix.counts, old.CID)
			}
			delete(ix.deliveries, path)
		}
		if d != nil {
			ix.deliveries[path] = *d
			ix.counts[d.CID]++
		}
	}
	for id, r := range tx.receipts {
		if r == nil {
			delete(ix.receipts, id)
		} else {
			ix.receipts[id] = *r
		}
	}
	if len(tx.objects)+len(tx.delivery) > 0 || tx.hasNewReceipt() {
		ix.revision = tx.rev
	}
	ix.next = tx.next
	ix.migrated = tx.migrated
}

// writeCatalog runs one idempotent operation: a committed receipt with the
// same ID answers a retry; otherwise fn builds the change set, which commits
// together with the new receipt.
func (rt *runtime) writeCatalog(u *user, id, fingerprint string, fn func(tx *catalogTx) (map[string]any, error)) (map[string]any, error) {
	uc := rt.userCatalog(u)
	uc.writeMu.Lock()
	defer uc.writeMu.Unlock()
	sid, h, err := uc.open(rt)
	if err != nil {
		return nil, err
	}
	defer rt.rpc.MMClose(h)
	ix := uc.current()
	if id != "" {
		if old, err := ix.receipt(id, fingerprint); err != nil || old != nil {
			return old, err
		}
	}
	tx := newCatalogTx(ix)
	result, err := fn(tx)
	if err != nil {
		return nil, err
	}
	if result == nil {
		result = map[string]any{}
	}
	result["catalog_revision"] = strconv.FormatUint(tx.rev, 10)
	result["storage_model"] = "hybrid/v1"
	if id != "" {
		tx.receipts[id] = &catalogReceipt{Expires: now() + catalogReceiptSeconds, Fingerprint: fingerprint, Result: catalogJSON(result)}
	}
	if err := rt.commitCatalog(uc, sid, h, tx); err != nil {
		return nil, err
	}
	return result, nil
}

func (uc *userCatalog) markDirty() {
	uc.pubMu.Lock()
	defer uc.pubMu.Unlock()
	t := time.Now()
	if uc.dirtySince.IsZero() {
		uc.dirtySince = t
	}
	uc.lastWrite = t
}
