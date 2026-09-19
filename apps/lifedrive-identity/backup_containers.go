package main

import "sort"

// Legacy backup containers.
//
// Before the household catalog, Backups were File-type MiMeis: a shared
// container (user.BackupMID), then one per device (device.BackupMID), plus
// those of forgotten devices (user.RetiredBackupMIDs). Their union is imported
// once into the catalog (catalog_runtime.go) and never written again; they
// stay referenced and readable, and the operator reset still empties them.

// backupContainers lists the legacy containers: each device's own in
// device-ID order, those of forgotten devices, then the shared one. Caller
// holds s.mu.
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
