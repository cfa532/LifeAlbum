package main

import (
	"errors"
	"strings"
)

// Leither permits allocating a MiMei handle without granting access to its
// contents. Both byte reads and directory reads must explicitly deny access;
// an empty result, missing version, or unrelated error is not evidence of privacy.
func nativePermissionDenied(err error) bool {
	return err != nil && strings.EqualFold(strings.TrimSpace(err.Error()), "1101:Permission denied")
}
func (rt *runtime) verifyPrivateRPC(mid, version string) error {
	handle, err := rt.rpc.MMOpen("", mid, version)
	if nativePermissionDenied(err) {
		return nil
	}
	if err != nil || handle == "" {
		return errors.New("could not verify native private MiMei access")
	}
	defer rt.rpc.MMClose(handle)
	_, readErr := rt.rpc.MFGetData(handle, 0, 1)
	_, listErr := rt.rpc.MFReaddir(handle, 1)
	if readErr == nil || listErr == nil {
		return errors.New("Leither permits anonymous reads of the private MiMei; household setup stopped")
	}
	if !nativePermissionDenied(readErr) || !nativePermissionDenied(listErr) {
		return errors.New("could not verify native private MiMei read permissions")
	}
	return nil
}
