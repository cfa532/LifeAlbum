package main

import (
	"errors"
	"path"
	"strings"
)

// removeUploadStage removes one of this service's unpublished staging trees
// with the caller's own household session. Leither V0.24.23 refused FilesRm
// for every session but the node administrator's, which forced this through a
// borrowed local administrator passport; V0.24.27 restores the right to the
// session that created the tree (verified on minipc, 2026-09-19). The guard
// stays: only trees under the user's work root may be removed here, and
// callers hold the drive gate and authorize the user before entering; neither
// the MID nor the root comes from a request.
func (rt *runtime) removeUploadStage(sid string, u *user, target string, recursive bool) error {
	failure := errors.New("lifedrive.drive.staging_cleanup_failed")
	if u == nil || u.State != "active" || !validMID(u.DriveMID) {
		return failure
	}
	root := workRoot(u)
	if path.Clean(target) != target || (target != root && !strings.HasPrefix(target, root+"/")) {
		return failure
	}
	if err := rt.rpc.FilesRm(sid, target, recursive, false); err != nil {
		return failure
	}
	return nil
}
