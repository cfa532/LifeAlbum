// Package model holds the cross-cutting data types shared by the database,
// media, and archive layers, kept dependency-free to avoid import cycles.
package model

import "time"

// MediaKind classifies a message's attachment.
type MediaKind string

const (
	KindNone  MediaKind = ""
	KindImage MediaKind = "image"
	KindVideo MediaKind = "video"
	KindVoice MediaKind = "voice"
	KindFile  MediaKind = "file"
	KindEmoji MediaKind = "emoji"
)

// Contact is one entry from contact.db.
type Contact struct {
	UserName string // wxid or chatroom id (the key WeChat hashes for folders)
	Alias    string // custom WeChat ID, if set
	Nickname string // display name
	Remark   string // the user's own remark name for this contact
	IsRoom   bool   // true for group chats (…@chatroom)
}

// Display returns the best human-readable name for a contact.
func (c Contact) Display() string {
	switch {
	case c.Remark != "":
		return c.Remark
	case c.Nickname != "":
		return c.Nickname
	case c.Alias != "":
		return c.Alias
	default:
		return c.UserName
	}
}

// MediaRef describes a message's attachment and where it resolved on disk.
type MediaRef struct {
	Kind    MediaKind
	MD5     string // content md5 from the DB row, if present
	Name    string // original file name, if present
	RelPath string // path under the account's msg/ dir, if found
	Missing bool   // referenced but not on disk (never downloaded or purged)
}

// Message is one normalized chat message.
type Message struct {
	LocalID    int64     // per-DB local row id
	Seq        int64     // monotonic sort sequence — the incremental high-water key
	Talker     string    // conversation username
	TalkerName string    // resolved conversation display name
	Sender     string    // actual sender username (matters in group chats)
	SenderName string    // resolved sender display name
	FromMe     bool      // true if the local user sent it
	Timestamp  time.Time // message time
	Type       int       // WeChat message type (low 32 bits of local_type)
	SubType    int       // appmsg subtype (high 32 bits of local_type), e.g. 57 reply, 5 link
	Text       string    // text content (or caption / summary for media)
	Media      *MediaRef // nil for plain text
	Raw        string    // raw content/XML, retained for later reprocessing
}
