package main

import (
	"errors"
	"log"
	"strconv"
	"time"
)

// Publication backs a catalog's committed database up as its single numbered
// version ("last"), which is what other nodes synchronize. Its cost grows with
// the number of rows, so writes are batched: a catalog is backed up once its
// writes pause, or after a bounded delay while they continue, and never more
// often than twice the previous backup's duration allows. Nothing here runs on
// a schedule; the worker wakes only while a catalog has unpublished changes.
const (
	publishQuietDelay = 2 * time.Second
	publishMaxDelay   = 30 * time.Second
	publishRetryMin   = 5 * time.Second
	publishRetryMax   = 5 * time.Minute
	// Leither finishes a backup even when the caller gives up, so a deadline
	// shorter than the backup reports a false failure and repeats the whole
	// copy. An 18,900-entry catalog usually takes under a minute, but took up to
	// 4m54s on gen8 (2026-12-29). Only the catalog worker and a drive's first
	// migration wait this long.
	catalogBackupTimeout = 10 * time.Minute
)

// When the catalog should next be backed up; zero when nothing is pending.
func (uc *userCatalog) publishDue() time.Time {
	uc.pubMu.Lock()
	defer uc.pubMu.Unlock()
	if uc.dirtySince.IsZero() {
		return time.Time{}
	}
	due := uc.lastWrite.Add(publishQuietDelay)
	if limit := uc.dirtySince.Add(publishMaxDelay); limit.Before(due) {
		due = limit
	}
	if uc.requested {
		due = time.Now()
	}
	if due.Before(uc.notBefore) {
		due = uc.notBefore
	}
	return due
}

// publishCatalog backs the catalog up and returns the revision the backup
// holds. Expired operation receipts are removed first, under the write lock.
// The backup itself runs without the write lock so writes continue; the
// published revision is read back from "last", so a write that raced the
// backup simply leaves the catalog dirty for the next one.
func (rt *runtime) publishCatalog(uc *userCatalog) (uint64, error) {
	uc.writeMu.Lock()
	sid, h, err := uc.open(rt)
	if err != nil {
		uc.writeMu.Unlock()
		return 0, err
	}
	ix := uc.current()
	tx := newCatalogTx(ix)
	for id, r := range ix.receipts {
		if r.Expires < now() {
			tx.receipts[id] = nil
		}
	}
	if len(tx.receipts) > 0 {
		err = rt.commitCatalog(uc, sid, h, tx)
	}
	_ = rt.rpc.MMClose(h)
	uc.pubMu.Lock()
	uc.requested = false
	uc.dirtySince = time.Time{}
	uc.pubMu.Unlock()
	uc.writeMu.Unlock()
	if err != nil {
		uc.markDirty()
		return 0, err
	}
	start := time.Now()
	_, err = rt.backupCatalog(sid, uc.owner.CatalogMID, "LifeDrive catalog")
	took := time.Since(start)
	var published uint64
	if err == nil {
		published, err = rt.lastCatalogRevision(sid, uc.owner.CatalogMID)
	}
	uc.pubMu.Lock()
	uc.notBefore = time.Now().Add(2 * took)
	uc.pubMu.Unlock()
	if err != nil {
		uc.markDirty()
		return 0, err
	}
	uc.indexMu.Lock()
	if uc.index != nil {
		uc.index.published = published
		if uc.index.revision > published {
			defer uc.markDirty()
		}
	}
	uc.indexMu.Unlock()
	return published, nil
}

func (rt *runtime) lastCatalogRevision(sid, mid string) (uint64, error) {
	last, err := rt.rpc.MMOpen(sid, mid, "last")
	if err != nil {
		return 0, err
	}
	meta, err := catalogMeta(rt, last)
	_ = rt.rpc.MMClose(last)
	if err != nil {
		return 0, err
	}
	if meta["revision"] == "" {
		return 0, nil
	}
	return strconv.ParseUint(meta["revision"], 36, 64)
}

// publishDueCatalogs backs up every catalog whose delay has passed and
// returns when the next one falls due (zero when none is pending).
func (rt *runtime) publishDueCatalogs() time.Time {
	rt.catalogsMu.Lock()
	catalogs := make([]*userCatalog, 0, len(rt.catalogs))
	for _, uc := range rt.catalogs {
		catalogs = append(catalogs, uc)
	}
	rt.catalogsMu.Unlock()
	next := time.Time{}
	for _, uc := range catalogs {
		due := uc.publishDue()
		if due.IsZero() {
			continue
		}
		if !due.After(time.Now()) {
			_, err := rt.publishCatalog(uc)
			uc.pubMu.Lock()
			if err != nil {
				uc.failures++
				wait := publishRetryMin << min(uc.failures-1, 6)
				if wait > publishRetryMax {
					wait = publishRetryMax
				}
				if later := time.Now().Add(wait); later.After(uc.notBefore) {
					uc.notBefore = later
				}
				// No names, paths or credentials in the log.
				log.Printf("LifeDrive catalog backup failed; retrying failures=%d error=%q", uc.failures, err.Error())
			} else {
				uc.failures = 0
			}
			uc.pubMu.Unlock()
			due = uc.publishDue()
			if due.IsZero() {
				continue
			}
		}
		if next.IsZero() || due.Before(next) {
			next = due
		}
	}
	return next
}

// requestPublish asks for the catalog to be backed up without waiting for its
// writes to pause ("Sync now" on a device).
func (rt *runtime) requestPublish(u *user) {
	uc := rt.userCatalog(u)
	uc.pubMu.Lock()
	if !uc.dirtySince.IsZero() {
		uc.requested = true
	}
	uc.pubMu.Unlock()
}

var errCatalogMigrating = errors.New("lifedrive.catalog.migrating: this drive is being upgraded; retry shortly")
