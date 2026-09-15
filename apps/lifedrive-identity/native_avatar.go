package main

import "fmt"

// Profile pictures for household users.
//
// The MApp kept the picture in the owner's profile MiMei; the household
// service keeps the user record instead, so it stores the image itself. The
// bytes go into one private MiMei per user, the same way an upload is staged,
// and the backed-up version's CID is pinned, so /ipfs/<cid> keeps serving it
// after that MiMei moves on to a newer picture.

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
	sid, err := rt.login(u)
	if err != nil {
		return "", err
	}
	mid, err := rt.rpc.MMCreate(sid, rt.cfg.AppID, avatarExt, "avatar:"+u.ID, fileType, rt.cfg.PrivateRight)
	if err != nil {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	handle, err := rt.rpc.MMOpen(sid, mid, "cur")
	if err != nil || handle == "" {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	// A smaller picture must not keep the tail of the one before it.
	if err := rt.rpc.MFTruncate(handle, 0); err != nil {
		_ = rt.rpc.MMClose(handle)
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	written, err := rt.rpc.MFSetData(handle, image, 0)
	_ = rt.rpc.MMClose(handle)
	if err != nil || written != len(image) {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	if _, err := rt.rpc.MMBackup(sid, mid, "avatar", "delref=false"); err != nil {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	stat, err := rt.rpc.FilesStat(sid, mimeiURL(mid, "last", "/"))
	cid := statHash(stat)
	if err != nil || !validSharedCID(cid) {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	if err := rt.rpc.IpfsPinAdd(sid, true, "/ipfs/"+cid); err != nil {
		return "", fmt.Errorf("lifedrive.profile.avatar_upload_failed")
	}
	return cid, nil
}
