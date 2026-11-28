package chatarchive

import "wechat-ingester/internal/lifedrive"

// PutBackupFile uploads data to an absolute backup-area path (its parent
// folders are created as needed) and returns once the bytes are staged on the
// node. It reuses the same chunked upload the encrypted chat archive uses, but
// for plaintext media buckets (e.g. the LINE media archive) that are stored as
// ordinary, directly viewable backup files rather than encrypted chat packs.
func PutBackupFile(c *lifedrive.Client, target string, data []byte) error {
	_, err := uploadFile(c, target, data, "")
	return err
}

// CommitBackups finalizes the staged uploads in the backup area, making them
// visible to the owner's other devices.
func CommitBackups(c *lifedrive.Client) error {
	_, err := c.Backup("backups.commit", nil, nil)
	return err
}
