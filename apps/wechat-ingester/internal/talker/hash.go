// Package talker maps a WeChat conversation username to the on-disk folder
// name WeChat uses for that conversation's media.
package talker

import (
	"crypto/md5"
	"encoding/hex"
)

// Hash returns the lowercase hex md5 of a conversation username. WeChat stores
// a conversation's attachments under msg/attach/<Hash(username)>/... , so this
// is how media is grouped by conversation even before the databases are
// decrypted.
//
// NOTE: confirmed for the folder-grouping convention; the exact per-file naming
// inside each folder still requires the decrypted message row (which carries
// the file's own md5 / name). Verify against the live schema on first decrypt.
func Hash(username string) string {
	sum := md5.Sum([]byte(username))
	return hex.EncodeToString(sum[:])
}
