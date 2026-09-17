package main

import (
	"fmt"
	"strings"
)

// Pin the immutable DAG on the recipient node, then attach the same CID to
// Files. FilesCopy links blocks; it does not download through the phone or
// re-upload bytes. The service holds the user's write gate across this call.
// Files calls take "ipfs/<cid>": "/ipfs/<cid>" names a path in the node's own
// Files tree and does not exist. IpfsPinAdd takes "/ipfs/<cid>" and turns
// "ipfs/<cid>" into "/ipfs/ipfs/<cid>" (both verified on V0.24.23).
func (rt *runtime) pinSharedFile(u *user, values map[string]string) (map[string]any, error) {
	cid := values["cid"]
	if !validSharedCID(cid) {
		return nil, fmt.Errorf("invalid IPFS CID")
	}
	name := cleanName(values["name"])
	if name == "" {
		return nil, fmt.Errorf("choose a valid file name")
	}
	path, err := normalizeObjectPath("/" + name)
	if err != nil {
		return nil, err
	}
	sid, err := rt.login(u)
	if err != nil {
		return nil, err
	}
	// Normalize CID encodings through Leither before comparing references:
	// a CIDv0 and its CIDv1 representation can identify the same DAG.
	source, err := rt.rpc.FilesStat(sid, "ipfs/"+cid)
	if err != nil || statHash(source) == "" {
		return nil, fmt.Errorf("the IPFS file could not be resolved on this node")
	}
	contentHash := statHash(source)
	existing, existsErr := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", path))
	if existsErr == nil && statHash(existing) != contentHash {
		return nil, fmt.Errorf("a different file already uses this name; choose another name")
	}
	if err := rt.rpc.IpfsPinAdd(sid, true, "/ipfs/"+cid); err != nil {
		return nil, fmt.Errorf("could not pin the IPFS file: %w", err)
	}
	if existsErr == nil {
		return map[string]any{"cid": cid, "pinned": true, "path": path}, nil
	}
	if err := rt.resetUploadStage(sid, u); err != nil {
		return nil, fmt.Errorf("CID pinned, but Files could not be updated; retry saving: %w", err)
	}
	if err := rt.rpc.FilesCopy(sid, "ipfs/"+cid, workPath(u, path), false); err != nil {
		return nil, fmt.Errorf("CID pinned, but its Files reference could not be added; retry saving: %w", err)
	}
	if _, err := rt.commit(sid, u); err != nil {
		rt.rollback(sid, u, func() { _ = rt.rpc.FilesRm(sid, workPath(u, path), true, false) })
		return nil, fmt.Errorf("CID pinned, but Files could not be committed; retry saving: %w", err)
	}
	stored, err := rt.rpc.FilesStat(sid, mimeiURL(u.DriveMID, "last", path))
	if err != nil || statHash(stored) != contentHash {
		return nil, fmt.Errorf("CID pinned, but its Files reference could not be verified; retry saving")
	}
	return map[string]any{"cid": cid, "pinned": true, "path": path}, nil
}

// Bare CID only. Leither validates the multihash itself. Paths, URLs and
// alternate namespaces cannot pass through this authenticated pin operation.
func validSharedCID(cid string) bool {
	base58 := "123456789ABCDEFGHJKLMNPQRSTUVWXYZabcdefghijkmnopqrstuvwxyz"
	alphabet, body := "", ""
	if strings.HasPrefix(cid, "Qm") && len(cid) == 46 {
		alphabet, body = base58, cid
	} else if len(cid) >= 10 && len(cid) <= 128 {
		if cid[0] == 'b' {
			alphabet, body = "abcdefghijklmnopqrstuvwxyz234567", cid[1:]
		} else if cid[0] == 'z' {
			alphabet, body = base58, cid[1:]
		}
	}
	if body == "" {
		return false
	}
	for _, c := range body {
		if !strings.ContainsRune(alphabet, c) {
			return false
		}
	}
	return true
}
