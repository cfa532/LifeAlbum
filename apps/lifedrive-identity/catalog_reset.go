package main

import (
	"errors"
	"sort"
)

// Only the stopped-service operator reset calls this. It removes every
// object, delivery and receipt row in bounded transactions, releasing each
// row's content reference with it, keeps the object-ID sequence so IDs are
// never reused, then backs up the empty catalog. Re-running it after an
// interruption continues from whatever rows remain.
func (rt *runtime) clearCatalogContent(u *user) error {
	uc := rt.userCatalog(u)
	uc.writeMu.Lock()
	defer uc.writeMu.Unlock()
	sid, h, err := uc.open(rt)
	if err != nil {
		return err
	}
	defer rt.rpc.MMClose(h)
	for {
		ix := uc.current()
		tx := newCatalogTx(ix)
		ids := make([]string, 0, len(ix.objects))
		for id := range ix.objects {
			ids = append(ids, id)
		}
		sort.Strings(ids)
		for _, id := range ids {
			if tx.rows() >= catalogChunkRows {
				break
			}
			tx.remove(*ix.objects[id])
		}
		for _, d := range ix.deliveries {
			if tx.rows() >= catalogChunkRows {
				break
			}
			tx.deleteDelivery(d)
		}
		for id := range ix.receipts {
			if tx.rows() >= catalogChunkRows {
				break
			}
			tx.receipts[id] = nil
		}
		if tx.rows() == 0 {
			break
		}
		if err := rt.commitCatalog(uc, sid, h, tx); err != nil {
			return err
		}
	}
	if _, err = rt.rpc.MMBackup(sid, u.CatalogMID, "empty catalog"); err != nil {
		return err
	}
	last, err := rt.rpc.MMOpen(sid, u.CatalogMID, "last")
	if err != nil {
		return err
	}
	defer rt.rpc.MMClose(last)
	rows, err := rt.rpc.Hscan(last, "objects", "", "", 1, false)
	if err != nil || len(rows) != 0 {
		return errors.New("empty catalog verification failed")
	}
	return nil
}
