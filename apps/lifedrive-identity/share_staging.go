package main

import (
	"errors"
	"strings"
)

// Files mutations require node authority, even when the household user owns
// the share MiMei. Keep that authority inside the node service and limit its
// CLI operations to these server-generated temporary trees. Never grant the
// household session access to the node Files root.
func shareStagingParts(path string) ([]string, error) {
	parts, err := splitCleanPath(path)
	if err != nil || len(parts) == 0 || (parts[0] != "lifedrive-shares" && parts[0] != "lifedrive-unions") || path != "/"+strings.Join(parts, "/") {
		return nil, errors.New("invalid share staging path")
	}
	return parts, nil
}

func (rt *runtime) ensureShareDirectory(sid, path string) error {
	parts, err := shareStagingParts(path)
	if err != nil || len(parts) < 2 {
		return errors.New("invalid share staging directory")
	}
	parent := "/"
	for _, name := range parts {
		current := joinPath(parent, name)
		exists, err := rt.childExists(sid, parent, name)
		if err != nil {
			return errors.New("share staging lookup failed")
		}
		if !exists {
			if err := rt.command("files", "mkdir", current, "--flush=false"); err != nil {
				// Another share may have created the common parent meanwhile.
				if exists, listErr := rt.childExists(sid, parent, name); listErr != nil || !exists {
					return errors.New("share staging directory creation failed")
				}
			}
		}
		parent = current
	}
	return nil
}

func (rt *runtime) copyShareContent(cid, destination string) error {
	parts, err := shareStagingParts(destination)
	if err != nil || len(parts) < 3 || !validSharedCID(cid) {
		return errors.New("invalid share staging copy")
	}
	return rt.command("files", "cp", "ipfs/"+cid, destination, "--flush=false")
}

func (rt *runtime) flushShareDirectory(sid, path string) (string, error) {
	parts, err := shareStagingParts(path)
	if err != nil || len(parts) < 2 {
		return "", errors.New("invalid share staging flush")
	}
	if err := rt.command("files", "flush", path); err != nil {
		return "", err
	}
	stat, err := rt.rpc.FilesStat(sid, path)
	if err != nil || !validSharedCID(statHash(stat)) {
		return "", errors.New("share staging tree could not be verified")
	}
	return statHash(stat), nil
}
