package main

import (
	"errors"
	"strings"
)

// Newer Leither nodes require an explicit Files write grant. A household
// authority owns its MiMeis but cannot create a top-level staging directory.
// Bootstrap only this account's internally resolved staging path using the
// local node CLI; never give a phone a node-admin session or grant the shared
// /lifedrive-work parent to a household authority.
func (rt *runtime) initializeProvisioningStage(sid string, owner *user) error {
	if owner == nil || (owner.State != "provisioning" && owner.State != "active") || !validMID(owner.DriveMID) || !validMID(owner.AuthorityUID) {
		return errors.New("invalid provisioning authority")
	}
	root := workRoot(owner)
	initialize := func() error {
		if _, err := rt.ensureDirectory(sid, root); err != nil {
			return err
		}
		_, err := rt.commit(sid, owner)
		return err
	}
	// Also handle an interrupted earlier attempt that created the directory
	// before it could grant access: existence alone does not prove write access.
	if err := initialize(); err == nil || !strings.HasPrefix(err.Error(), "5006:") {
		return err
	}
	for _, directory := range []string{"/lifedrive-work", root} {
		if _, err := rt.rpc.FilesLs(sid, directory); err == nil {
			continue
		}
		if err := rt.command("files", "mkdir", directory); err != nil {
			// Another provisioning request may have created the parent.
			if _, readErr := rt.rpc.FilesLs(sid, directory); readErr != nil {
				return errors.New("node could not prepare the account storage directory")
			}
		}
	}
	if err := rt.command("files", "setright", "--uid", owner.AuthorityUID, "--dir", root, "--right", "write"); err != nil {
		return errors.New("node could not grant the account access to its storage directory")
	}
	return initialize()
}
