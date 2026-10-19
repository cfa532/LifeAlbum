package main

import (
	"fmt"
	"log"
)

// Profile pictures for household users.
//
// The MApp kept the picture in the owner's profile MiMei; the household
// service keeps the user record instead, so it stores the image itself. The
// bytes go into one private MiMei per user, the same way an upload is staged,
// and the user's identity MiMei references the CID when the profile is saved.

const (
	avatarExt      = "lifedrive.profile-avatar/v1"
	maxAvatarBytes = 1_500_000
)

func avatarMediaType(value string) bool {
	switch value {
	case "image/jpeg", "image/png", "image/webp", "image/gif", "image/avif":
		return true
	}
	return false
}

func (rt *runtime) storeAvatar(u *user, image []byte) (string, error) {
	// The client is told one code whichever step failed, so the step and its
	// cause go to the node log.
	failed := func(step string, cause error) (string, error) {
		log.Printf("avatar %s failed: %v", step, cause)
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, avatarExt, "avatar:"+u.ID, fileType, rt.cfg.PrivateRight)
	if err != nil {
		return failed("create", err)
	}
	handle, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil || handle == "" {
		return failed("open", fmt.Errorf("handle %q: %v", handle, err))
	}
	// A smaller picture must not keep the tail of the one before it.
	if err := rt.rpc.MFTruncate(handle, 0); err != nil {
		_ = rt.rpc.MMClose(handle)
		return failed("truncate", err)
	}
	written, err := rt.rpc.MFSetData(handle, image, 0)
	_ = rt.rpc.MMClose(handle)
	if err != nil || written != len(image) {
		return failed("write", fmt.Errorf("wrote %d of %d: %v", written, len(image), err))
	}
	if _, err := rt.rpc.MMBackup(sid, mid, "avatar", "delref=false"); err != nil {
		return failed("backup", err)
	}
	stat, err := rt.rpc.FilesStat(sid, mimeiURL(mid, "last", "/"))
	cid := statHash(stat)
	if err != nil || !validSharedCID(cid) {
		return failed("stat", fmt.Errorf("cid %q: %v", cid, err))
	}
	// identity adds the CID with MMAddRef before backing up the user record.
	// That reference pins internally; direct IpfsPinAdd requires a system user.
	return cid, nil
}
