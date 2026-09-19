package main

import "errors"

// The caller selects an area, never a MiMei. Authority and container IDs come
// exclusively from the authenticated account journal.
func storageArea(value string) (string, error) {
	if value == "" || value == "files" {
		return "files", nil
	}
	if value == "backups" {
		return value, nil
	}
	return "", errors.New("unknown storage area")
}

func storageUser(u *user, area string) (*user, error) {
	if u == nil {
		return nil, errors.New("account unavailable")
	}
	area, err := storageArea(area)
	if err != nil {
		return nil, err
	}
	owner := *u
	owner.CatalogArea = area
	owner.Devices = nil
	if area == "backups" {
		owner.DriveMID = u.BackupMID
	}
	if owner.DriveMID == "" {
		return nil, errors.New("storage area unavailable; update the node")
	}
	return &owner, nil
}

func (rt *runtime) provisionBackups(u *user) error {
	sid, err := rt.login(u)
	if err != nil {
		return err
	}
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, "lifedrive.user-backups/v1", "backups:"+u.ID, 1, rt.cfg.PrivateRight)
	if err != nil || mid == "" || mid == u.DriveMID || (u.BackupMID != "" && u.BackupMID != mid) {
		return errors.New("private backup container creation failed")
	}
	right, err := rt.rpc.MMGetRight(sid, mid, "")
	if err != nil || right != rt.cfg.PrivateRight {
		return errors.New("backup container rights could not be verified")
	}
	if err := rt.verifyPrivateRPC(mid, "cur"); err != nil {
		return err
	}
	owner := *u
	owner.DriveMID = mid
	if err := rt.initializeContainer(sid, &owner); err != nil {
		return err
	}
	if err := rt.verifyPrivateRPC(mid, "last"); err != nil {
		return err
	}
	u.BackupMID = mid
	return rt.route(u, false)
}

// Used only during provisioning, before accepting requests for the container.
func (rt *runtime) initializeContainer(sid string, owner *user) error {
	versions, err := rt.containerVersions(sid, owner.DriveMID)
	if err != nil {
		return err
	}
	if len(versions) == 0 {
		if _, err := rt.ensureDirectory(sid, workRoot(owner)); err != nil {
			return err
		}
		if _, err := rt.commit(sid, owner); err != nil {
			return err
		}
	}
	_, err = rt.driveOpen(sid, owner)
	return err
}
