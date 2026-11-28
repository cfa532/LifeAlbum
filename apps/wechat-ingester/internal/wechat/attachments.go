package wechat

import (
	"encoding/hex"
	"encoding/xml"
	"errors"
	"fmt"
	"io/fs"
	"os"
	"path/filepath"
	"regexp"
	"sort"
	"strings"
	"time"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/db"
	"wechat-ingester/internal/media"
)

type AttachmentStore interface {
	AddFile(source, path, name, kind, format, conversation string) (*archive.Attachment, error)
	AddBytes(source string, data []byte, name, kind, format, conversation string, when time.Time) (*archive.Attachment, error)
	Existing(source string) *archive.Attachment
	Catalog() []*archive.Attachment
	Finish() error
}

type attachmentCapture struct {
	store   AttachmentStore
	byName  map[string][]*archive.Attachment
	byHash  map[string][]*archive.Attachment
	byMD5   map[string][]*archive.Attachment
	voices  map[string]*archive.Attachment
	paths   map[string]string
	// recFiles indexes note folders (see recFolder): folder -> file name
	// within it (Img/3, V/4.mp4, ...) -> stored item.
	recFiles map[string]map[string]*archive.Attachment
	missing  int
}

// indexNoteFile records a stored file that WeChat saved for a note block.
// A note's pictures are found by the checksum of their decoded image, which
// is what the note lists, so the preview's MD5 also leads to the original.
func (c *attachmentCapture) indexNoteFile(item *archive.Attachment, relative string) {
	folder, rest := recFolder(relative)
	if folder == "" {
		return
	}
	if c.recFiles[folder] == nil {
		c.recFiles[folder] = map[string]*archive.Attachment{}
	}
	c.recFiles[folder][rest] = item
	if item.Preview != nil && item.Preview.MD5 != "" {
		c.byMD5[item.Preview.MD5] = append(c.byMD5[item.Preview.MD5], item)
	}
}

var attachmentHashRE = regexp.MustCompile(`[0-9a-fA-F]{32}`)

func newAttachmentCapture(dbDir, work string, keys map[string][]byte, talkers map[string]string, store AttachmentStore, img ImageKey, ffmpeg string) (*attachmentCapture, error) {
	c := &attachmentCapture{store: store, byName: map[string][]*archive.Attachment{}, byHash: map[string][]*archive.Attachment{}, byMD5: map[string][]*archive.Attachment{}, voices: map[string]*archive.Attachment{}, paths: map[string]string{}, recFiles: map[string]map[string]*archive.Attachment{}}
	msgDir := filepath.Join(filepath.Dir(dbDir), "msg")
	// An absent msg/ holds no local files, exactly like AddFile's missing-file
	// case: journaled captures still resolve below and text backup proceeds.
	// An unreadable or non-directory msg/ still stops the capture.
	walk := true
	if info, err := os.Stat(msgDir); os.IsNotExist(err) {
		walk = false
		fmt.Println("WeChat has no local attachment folder; backing up chats with previously captured attachments")
	} else if err != nil || !info.IsDir() {
		return nil, errors.New("WeChat attachment directory could not be opened; attachment capture stopped")
	}
	count := 0
	visit := func(path string, entry fs.DirEntry, walkErr error) error {
		if walkErr != nil {
			return walkErr
		}
		if entry.IsDir() || entry.Type()&os.ModeSymlink != 0 || entry.Name() == ".DS_Store" {
			return nil
		}
		info, e := entry.Info()
		if e != nil {
			return e
		}
		if !info.Mode().IsRegular() {
			return nil
		}
		rel, e := filepath.Rel(msgDir, path)
		if e != nil {
			return e
		}
		rel = filepath.ToSlash(rel)
		conversation := ""
		parts := strings.Split(rel, "/")
		if len(parts) > 2 && parts[0] == "attach" {
			talker := talkers[parts[1]]
			if talker == "" {
				talker = parts[1]
			}
			conversation = archive.SenderID(talker)
		}
		format := strings.ToLower(strings.TrimPrefix(filepath.Ext(path), "."))
		kind := "file"
		switch format {
		case "dat":
			kind = "image"
			format = "wechat-dat"
		case "jpg", "jpeg", "png", "gif", "webp", "heic":
			kind = "image"
		case "mp4", "mov", "mkv":
			kind = "video"
		case "mp3", "m4a", "wav", "silk", "amr":
			kind = "audio"
		}
		if isRecImage(rel) {
			kind, format = "image", "wechat-dat"
		}
		item, e := store.AddFile("file/"+rel, path, entry.Name(), kind, format, conversation)
		if e != nil {
			return e
		}
		if item == nil {
			return nil
		}
		if format == "wechat-dat" && item.Format != format {
			// Captured as a plain file before note pictures were recognized.
			item.Kind, item.Format = kind, format
		}
		c.paths[item.ID] = rel
		c.byName[entry.Name()] = append(c.byName[entry.Name()], item)
		for _, hash := range attachmentHashRE.FindAllString(entry.Name(), -1) {
			c.byHash[strings.ToLower(hash)] = append(c.byHash[strings.ToLower(hash)], item)
		}
		if item.MD5 != "" {
			c.byMD5[item.MD5] = append(c.byMD5[item.MD5], item)
		}
		if format == "wechat-dat" && item.Preview == nil {
			if e = c.previewImage(item, path, rel, img, ffmpeg); e != nil {
				return e
			}
		}
		c.indexNoteFile(item, rel)
		count++
		if count%2000 == 0 {
			fmt.Printf("captured %d local attachment files\n", count)
		}
		return nil
	}
	var err error
	if walk {
		err = filepath.WalkDir(msgDir, visit)
	}
	if err != nil {
		return nil, fmt.Errorf("attachment capture: %w", err)
	}
	for _, item := range store.Catalog() {
		inferAttachmentType(item)
		if item.Kind == "preview" || c.paths[item.ID] != "" || item.RelativePath == "" || strings.HasPrefix(item.RelativePath, "voice/") {
			continue
		}
		c.paths[item.ID] = item.RelativePath
		c.indexNoteFile(item, item.RelativePath)
		c.byName[item.Name] = append(c.byName[item.Name], item)
		for _, hash := range attachmentHashRE.FindAllString(item.Name, -1) {
			c.byHash[strings.ToLower(hash)] = append(c.byHash[strings.ToLower(hash)], item)
		}
		if item.MD5 != "" {
			c.byMD5[item.MD5] = append(c.byMD5[item.MD5], item)
		}
	}
	// Match database MD5 references to exact local names. No directory-wide or
	// sole-file guessing: an unavailable original stays explicitly unavailable.
	hardlink := filepath.Join(work, "attachment-hardlink.db")
	if err = decryptWithMap(filepath.Join(dbDir, "hardlink", "hardlink.db"), hardlink, keys); err != nil {
		return nil, fmt.Errorf("attachment file mapping: %w", err)
	}
	for _, table := range []string{"image_hardlink_info_v4", "video_hardlink_info_v4", "file_hardlink_info_v4"} {
		rows, e := db.Query(hardlink, "SELECT md5,file_name FROM "+table)
		if e != nil {
			return nil, e
		}
		for _, r := range rows {
			hash := strings.ToLower(str(r["md5"]))
			name := str(r["file_name"])
			for _, candidate := range c.byName[name] {
				if table == "file_hardlink_info_v4" && candidate.MD5 != hash {
					continue
				}
				c.byMD5[hash] = append(c.byMD5[hash], candidate)
			}
			if hash != "" {
				for _, filenameHash := range attachmentHashRE.FindAllString(name, -1) {
					for _, candidate := range c.byHash[strings.ToLower(filenameHash)] {
						if table != "file_hardlink_info_v4" || candidate.MD5 == hash {
							c.byMD5[hash] = append(c.byMD5[hash], candidate)
						}
					}
				}
			}
		}
	}
	if err = c.captureVoices(dbDir, work, keys); err != nil {
		return nil, err
	}
	fmt.Printf("captured %d local attachment files and %d voice records\n", count, len(c.voices))
	return c, nil
}

func (c *attachmentCapture) previewImage(item *archive.Attachment, path, relative string, img ImageKey, ffmpeg string) error {
	// A downloaded original may replace a smaller image at the same path.
	// Its preview must follow the source content, not just the file name.
	source := "preview/" + relative + "/" + item.SHA256
	if previous := c.store.Existing(source); previous != nil {
		item.Preview = previous
		item.PreviewID = previous.ID
		return nil
	}
	f, err := os.Open(path)
	if err != nil {
		return err
	}
	header := make([]byte, 16)
	n, _ := f.Read(header)
	f.Close()
	// Preserve encrypted originals even when this account's separate image key
	// is unavailable. Never label undecodable bytes as JPEG or a valid preview.
	if IsDatV4(header[:n]) && len(img.AES) != 16 {
		return nil
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var decoded []byte
	var format string
	if IsDatV4(raw) {
		decoded, format, err = DecodeDatV4(raw, img.AES, img.XOR)
	} else {
		decoded, format, err = media.DecodeDat(raw)
	}
	if err != nil {
		return nil
	}
	if IsWxgf(decoded) {
		decoded, _, err = WxgfToImage(decoded, ffmpeg)
		format = "jpg"
	}
	if err != nil || format == "bin" || format == "" {
		return nil
	}
	preview, err := c.store.AddBytes(source, decoded, strings.TrimSuffix(item.Name, filepath.Ext(item.Name))+"."+format, "preview", format, item.ConversationID, time.Time{})
	if err != nil {
		return err
	}
	item.Preview = preview
	item.PreviewID = preview.ID
	return nil
}

func (c *attachmentCapture) captureVoices(dbDir, work string, keys map[string][]byte) error {
	paths, err := filepath.Glob(filepath.Join(dbDir, "message", "media_*.db"))
	if err != nil {
		return err
	}
	sort.Strings(paths)
	for _, path := range paths {
		plain := filepath.Join(work, "voice-"+filepath.Base(path))
		if err = decryptWithMap(path, plain, keys); err != nil {
			return fmt.Errorf("voice attachment database: %w", err)
		}
		names := loadName2Id(plain)
		rows, e := db.Query(plain, "SELECT rowid AS rid,chat_name_id,create_time,local_id,svr_id,length(voice_data) AS size FROM VoiceInfo WHERE length(voice_data)>0")
		if e != nil {
			return e
		}
		for _, row := range rows {
			server := toInt(row["svr_id"])
			talker := names[toInt(row["chat_name_id"])]
			source := fmt.Sprintf("voice/%s/%d/%d", filepath.Base(path), server, toInt(row["rid"]))
			item := c.store.Existing(source)
			if item == nil {
				data, e := db.Query(plain, fmt.Sprintf("SELECT hex(voice_data) AS data FROM VoiceInfo WHERE rowid=%d", toInt(row["rid"])))
				if e != nil {
					return e
				}
				if len(data) != 1 {
					return errors.New("voice record disappeared during capture")
				}
				payload, e := hex.DecodeString(str(data[0]["data"]))
				if e != nil {
					return e
				}
				format := "bin"
				if strings.Contains(string(payload[:min(len(payload), 16)]), "SILK") {
					format = "silk"
				} else if strings.HasPrefix(string(payload), "#!AMR") {
					format = "amr"
				}
				ct := toInt(row["create_time"])
				item, e = c.store.AddBytes(source, payload, fmt.Sprintf("voice-%d.%s", server, format), "audio", format, archive.SenderID(talker), time.Unix(ct/msgTimeDiv(ct), 0))
				if e != nil {
					return e
				}
			}
			if server != 0 {
				c.voices[fmt.Sprintf("%s:%d", talker, server)] = item
			}
		}
	}
	return nil
}

func (c *attachmentCapture) resolve(kind int, body string, packed []byte, talkerHash, talker string, serverID int64, conversation string, when int64) (resolved *archive.Attachment) {
	defer func() {
		if resolved == nil {
			return
		}
		inferAttachmentType(resolved)
		if kind == 3 && resolved.Format == "wechat-dat" {
			relative := c.paths[resolved.ID]
			family, rank := imageVariant(relative)
			if rank != 2 && strings.HasPrefix(relative, "attach/") && strings.HasSuffix(relative, ".dat") {
				if thumb := c.store.Existing("file/" + family + "_t.dat"); thumb != nil {
					resolved.Thumbnail = thumb.Preview
				}
			}
		}
		// WeChat keeps a cover beside each downloaded video: <md5>.jpg, and
		// a smaller <md5>_thumb.jpg. Bubbles show it as the video's preview.
		if kind == 43 && resolved.Kind == "video" {
			if relative := c.paths[resolved.ID]; strings.HasPrefix(relative, "video/") {
				family, _ := videoVariant(relative)
				base := strings.TrimSuffix(family, filepath.Ext(family))
				for _, suffix := range []string{".jpg", "_thumb.jpg"} {
					if cover := c.store.Existing("file/" + base + suffix); cover != nil && cover.Kind == "image" {
						resolved.Thumbnail = cover
						break
					}
				}
			}
		}
		// Link the stored item, not the per-message file-name copy below.
		linkAttachment(resolved, conversation, when)
		// A cover standing in for a video that was never downloaded: the apps
		// draw WeChat bubbles from the thumbnail, so the message's copy names
		// the cover as its own thumbnail. The stored item stays unchanged.
		if kind == 43 && resolved.Kind == "image" {
			copy := *resolved
			copy.Thumbnail = resolved
			resolved = &copy
		}
		if kind == 49 {
			name, ext := fileAttachmentMetadata(body)
			if name != "" && ext != "" {
				if resolved.OriginalName == "" {
					resolved.OriginalName = name
					resolved.OriginalExtension = ext
					resolved.MIMEType = attachmentMIME(ext)
				}
				copy := *resolved
				copy.Name = name
				copy.OriginalName = name
				copy.OriginalExtension = ext
				copy.MIMEType = attachmentMIME(ext)
				resolved = &copy
			}
		}
	}()

	if kind == 49 {
		pos := strings.IndexByte(body, '<')
		if pos < 0 {
			return nil
		}
		var app struct {
			App struct {
				Type int `xml:"type"`
			} `xml:"appmsg"`
		}
		if xml.Unmarshal([]byte(body[pos:]), &app) != nil || app.App.Type != 6 {
			return nil
		}
	}
	if kind == 34 {
		if item := c.voices[fmt.Sprintf("%s:%d", talker, serverID)]; item != nil {
			return item
		}
		c.missing++
		return nil
	}
	if kind != 3 && kind != 43 && kind != 47 && kind != 49 {
		return nil
	}
	if item := c.lookup(packed, body, func(candidates []*archive.Attachment) *archive.Attachment {
		return c.choose(candidates, talkerHash, kind)
	}); item != nil {
		return item
	}
	if kind != 49 || strings.Contains(body, "<type>6</type>") {
		c.missing++
	}
	// WeChat keeps a video's cover even when it never downloaded the video.
	// The video itself stays counted as missing; its message shows the cover.
	if kind == 43 {
		return c.lookup(packed, body, c.videoCover)
	}
	return nil
}

// linkAttachment records that a stored item belongs to conversation's message
// at when. Deletion cutoffs keep or drop an attachment's packs by these links.
func linkAttachment(item *archive.Attachment, conversation string, when int64) {
	if item.ConversationID == "" {
		item.ConversationID = conversation
	} else if item.ConversationID != conversation {
		known := false
		for _, value := range item.ConversationIDs {
			if value == conversation {
				known = true
				break
			}
		}
		if !known {
			item.ConversationIDs = append(item.ConversationIDs, conversation)
		}
	}
	if item.ConversationTimes == nil {
		item.ConversationTimes = map[string]int64{}
	}
	item.ConversationTimes[conversation] = max(item.ConversationTimes[conversation], when)
}

// lookup tries pick on the candidates for each hash a message names: first
// the hashes in its packed info, then the md5 fields of its XML body.
func (c *attachmentCapture) lookup(packed []byte, body string, pick func([]*archive.Attachment) *archive.Attachment) *archive.Attachment {
	for _, hash := range attachmentHashRE.FindAllString(string(packed), -1) {
		if item := pick(c.byHash[strings.ToLower(hash)]); item != nil {
			return item
		}
	}
	pos := strings.IndexByte(body, '<')
	if pos < 0 {
		return nil
	}
	decoder := xml.NewDecoder(strings.NewReader(body[pos:]))
	field := ""
	for {
		token, err := decoder.Token()
		if err != nil {
			return nil
		}
		switch v := token.(type) {
		case xml.StartElement:
			field = strings.ToLower(v.Name.Local)
			for _, a := range v.Attr {
				if strings.Contains(strings.ToLower(a.Name.Local), "md5") {
					if item := pick(c.byMD5[strings.ToLower(a.Value)]); item != nil {
						return item
					}
				}
			}
		case xml.CharData:
			if strings.Contains(field, "md5") {
				if item := pick(c.byMD5[strings.ToLower(strings.TrimSpace(string(v)))]); item != nil {
					return item
				}
			}
		}
	}
}

// videoCover picks the cover WeChat saved for one video, <md5>.jpg before the
// smaller <md5>_thumb.jpg. Covers of different videos are ambiguous: none.
func (c *attachmentCapture) videoCover(candidates []*archive.Attachment) *archive.Attachment {
	var best *archive.Attachment
	bestBase, bestRank := "", 0
	for _, item := range candidates {
		relative := c.paths[item.ID]
		if item.Kind != "image" || !strings.HasPrefix(relative, "video/") {
			continue
		}
		base, rank := strings.TrimSuffix(relative, ".jpg"), 0
		if strings.HasSuffix(relative, "_thumb.jpg") {
			base, rank = strings.TrimSuffix(relative, "_thumb.jpg"), 1
		} else if base == relative {
			continue
		}
		if best != nil && base != bestBase {
			return nil
		}
		if best == nil || rank < bestRank {
			best, bestBase, bestRank = item, base, rank
		}
	}
	return best
}

// WeChat keeps a video's original, <md5>_raw.mp4, beside the copy it plays,
// <md5>.mp4. Both are the same video; the played copy is preferred.
func videoVariant(path string) (family string, rank int) {
	ext := filepath.Ext(path)
	base := strings.TrimSuffix(path, ext)
	if strings.HasSuffix(base, "_raw") {
		return strings.TrimSuffix(base, "_raw") + ext, 1
	}
	return path, 0
}

func imageVariant(path string) (family string, rank int) {
	switch {
	case strings.HasSuffix(path, "_h.dat"):
		return strings.TrimSuffix(path, "_h.dat"), 0
	case strings.HasSuffix(path, "_t.dat"):
		return strings.TrimSuffix(path, "_t.dat"), 2
	case strings.HasSuffix(path, ".dat"):
		return strings.TrimSuffix(path, ".dat"), 1
	default:
		return path, 1
	}
}

// A message can refer to the thumbnail's own hash. Resolve that exact
// match first, then check for a decodable original in the same directory.
func (c *attachmentCapture) bestImageVariant(item *archive.Attachment, relative string) *archive.Attachment {
	if item.Format != "wechat-dat" || !strings.HasPrefix(relative, "attach/") || !strings.HasSuffix(relative, ".dat") {
		return item
	}
	family, rank := imageVariant(relative)
	for index, suffix := range []string{"_h.dat", ".dat", "_t.dat"} {
		// Keep a displayable match if the higher-quality variants cannot be decoded.
		if index > rank && item.Preview != nil {
			break
		}
		if sibling := c.store.Existing("file/" + family + suffix); sibling != nil && sibling.Preview != nil {
			return sibling
		}
	}
	return item
}

func (c *attachmentCapture) choose(candidates []*archive.Attachment, talkerHash string, kind int) *archive.Attachment {
	var choices []*archive.Attachment
	seen := map[string]bool{}
	for _, item := range candidates {
		if kind == 3 && item.Kind != "image" {
			continue
		}
		if kind == 43 && item.Kind != "video" {
			continue
		}
		path := c.paths[item.ID]
		if strings.HasPrefix(path, "attach/") && !strings.HasPrefix(path, "attach/"+talkerHash+"/") {
			continue
		}
		if kind == 3 {
			item = c.bestImageVariant(item, path)
		}
		if seen[item.ID] {
			continue
		}
		seen[item.ID] = true
		choices = append(choices, item)
	}
	if len(choices) == 0 {
		return nil
	}
	var local []*archive.Attachment
	for _, item := range choices {
		if strings.HasPrefix(c.paths[item.ID], "attach/"+talkerHash+"/") {
			local = append(local, item)
		}
	}
	if len(local) > 0 {
		choices = local
	}
	sort.Slice(choices, func(i, j int) bool {
		if kind == 43 {
			_, leftRank := videoVariant(choices[i].Name)
			_, rightRank := videoVariant(choices[j].Name)
			if leftRank != rightRank {
				return leftRank < rightRank
			}
		}
		_, leftRank := imageVariant(choices[i].Name)
		_, rightRank := imageVariant(choices[j].Name)
		if leftRank != rightRank {
			return leftRank < rightRank
		}
		if choices[i].Name == choices[j].Name && choices[i].Time != choices[j].Time {
			return choices[i].Time > choices[j].Time
		}
		return choices[i].ID < choices[j].ID
	})
	best := choices[0]
	bestFamily, _ := imageVariant(c.paths[best.ID])
	bestVideo, _ := videoVariant(c.paths[best.ID])
	for _, other := range choices[1:] {
		family, _ := imageVariant(c.paths[other.ID])
		video, _ := videoVariant(c.paths[other.ID])
		if other.SHA256 != best.SHA256 && !(kind == 3 && bestFamily != "" && family == bestFamily) &&
			!(kind == 43 && bestVideo != "" && video == bestVideo) {
			return nil
		}
	}
	return best
}
