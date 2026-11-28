package wechat

import (
	"encoding/xml"
	"fmt"
	"path"
	"sort"
	"strings"

	"wechat-ingester/internal/archive"
)

// noteSubType is the appmsg subtype of a WeChat note (笔记): a rich message
// whose blocks are listed in <recorditem>, an XML document inside the appmsg.
const noteSubType = 24

// noteData is one <dataitem> of a note's <datalist>, in display order.
type noteData struct {
	Type     int    `xml:"datatype,attr"`
	HTMLID   string `xml:"htmlid,attr"`
	Desc     string `xml:"datadesc"`
	Title    string `xml:"datatitle"`
	Format   string `xml:"datafmt"`
	FullMD5  string `xml:"fullmd5"`
	ThumbMD5 string `xml:"thumbfullmd5"`
	Location struct {
		Name  string `xml:"poiname"`
		Label string `xml:"label"`
	} `xml:"locitem"`
}

// parseNote returns a note's blocks, or nil when body is not a note.
// Group-chat content is prefixed with "<sender>:\n" before the XML.
func parseNote(body string) []noteData {
	i := strings.IndexByte(body, '<')
	if i < 0 {
		return nil
	}
	var outer struct {
		App struct {
			Type   int    `xml:"type"`
			Record string `xml:"recorditem"`
		} `xml:"appmsg"`
	}
	if xml.Unmarshal([]byte(body[i:]), &outer) != nil || outer.App.Type != noteSubType || outer.App.Record == "" {
		return nil
	}
	var record struct {
		Items []noteData `xml:"datalist>dataitem"`
	}
	if xml.Unmarshal([]byte(outer.App.Record), &record) != nil {
		return nil
	}
	return record.Items
}

// noteText is a note's whole text: its text blocks and the names of its
// locations, one per line. It stands in for the note wherever only text fits.
func noteText(items []noteData) string {
	var lines []string
	for _, item := range items {
		if text := noteBlockText(item); text != "" {
			lines = append(lines, text)
		}
	}
	return strings.Join(lines, "\n")
}

func noteBlockText(item noteData) string {
	switch item.Type {
	case 1:
		return strings.TrimSpace(item.Desc)
	case 6:
		return strings.TrimSpace(strings.Join(nonEmpty(item.Location.Name, item.Location.Label), "\n"))
	}
	return ""
}

func nonEmpty(values ...string) []string {
	var out []string
	for _, v := range values {
		if v = strings.TrimSpace(v); v != "" {
			out = append(out, v)
		}
	}
	return out
}

// recFolder is the per-message folder WeChat saves a note's files in,
// attach/<chat>/<yyyy-mm>/Rec/<id>, for a file relative to msg/. A block's
// files are named by its position in the note: Img/<n> (and the thumbnail
// Img/<n>_t), V/<n>.mp4, F/<n>/<name>, Dat/0/0 for the note's own page.
func recFolder(relative string) (folder, rest string) {
	parts := strings.SplitN(relative, "/", 6)
	if len(parts) < 6 || parts[0] != "attach" || parts[3] != "Rec" {
		return "", ""
	}
	return strings.Join(parts[:5], "/"), parts[5]
}

// isRecImage reports whether relative is a picture saved for a note block.
// WeChat stores them in its .dat image format without the extension.
func isRecImage(relative string) bool {
	_, rest := recFolder(relative)
	return strings.HasPrefix(rest, "Img/") && !strings.Contains(strings.TrimPrefix(rest, "Img/"), "/")
}

// noteItems resolves a note's blocks to the files WeChat saved for it. The
// folder's name is not derived from the message, so it is found through the
// blocks' content checksums; a note never opened on this computer has no
// folder, and its media blocks keep only their kind and name.
func (c *attachmentCapture) noteItems(items []noteData, talkerHash, conversation string, when int64) []archive.NoteItem {
	folder := c.noteFolder(items, talkerHash)
	files := c.recFiles[folder]
	file := func(name string) *archive.Attachment { return files[name] }
	withPrefix := func(prefix string) *archive.Attachment {
		var names []string
		for name := range files {
			if strings.HasPrefix(name, prefix) {
				names = append(names, name)
			}
		}
		sort.Strings(names)
		if len(names) == 0 {
			return nil
		}
		return files[names[0]]
	}
	var out []archive.NoteItem
	for index, item := range items {
		switch item.Type {
		case 1, 6:
			if text := noteBlockText(item); text != "" {
				out = append(out, archive.NoteItem{Kind: "text", Text: text})
			}
		case 2:
			block := archive.NoteItem{Kind: "image"}
			full, thumb := file(fmt.Sprintf("Img/%d", index)), file(fmt.Sprintf("Img/%d_t", index))
			if full != nil {
				block.Attachment = c.linkNoteFile(full, conversation, when)
				if thumb != nil && thumb.Preview != nil {
					copy := *block.Attachment
					copy.Thumbnail = thumb.Preview
					block.Attachment = &copy
				}
			} else if thumb != nil {
				// Only the small picture was saved. It is still the bubble's
				// thumbnail: the apps show a WeChat picture only through
				// one, and Img/<n>_t has no "_t.dat" name to be recognized by.
				linked := c.linkNoteFile(thumb, conversation, when)
				copy := *linked
				copy.Thumbnail = thumb.Preview
				block.Attachment = &copy
			}
			out = append(out, block)
		case 4:
			block := archive.NoteItem{Kind: "video"}
			if video := withPrefix(fmt.Sprintf("V/%d.", index)); video != nil {
				block.Attachment = c.linkNoteFile(video, conversation, when)
				if thumb := file(fmt.Sprintf("Img/%d_t", index)); thumb != nil && thumb.Preview != nil {
					copy := *block.Attachment
					copy.Thumbnail = thumb.Preview
					block.Attachment = &copy
				}
			}
			out = append(out, block)
		case 8:
			if item.HTMLID == "WeNoteHtmlFile" {
				continue // the note's own page; its blocks are listed here already
			}
			name := path.Base(strings.ReplaceAll(strings.TrimSpace(item.Title), "\\", "/"))
			if name == "." || name == "/" {
				name = ""
			}
			block := archive.NoteItem{Kind: "file", Name: name}
			if stored := withPrefix(fmt.Sprintf("F/%d/", index)); stored != nil {
				linked := c.linkNoteFile(stored, conversation, when)
				copy := *linked
				if name != "" {
					ext := attachmentExtension(strings.TrimPrefix(path.Ext(name), "."))
					copy.Name, copy.OriginalName = name, name
					if ext != "" {
						copy.OriginalExtension, copy.MIMEType = ext, attachmentMIME(ext)
					}
				}
				block.Attachment = &copy
			}
			out = append(out, block)
		default:
			if text := strings.TrimSpace(strings.Join(nonEmpty(item.Title, item.Desc), "\n")); text != "" {
				out = append(out, archive.NoteItem{Kind: "other", Text: text})
			}
		}
	}
	return out
}

// noteFolder finds the Rec folder holding a note's files: the one whose
// files carry the checksums the note lists. The same note forwarded twice
// has two identical folders; one in this chat is preferred.
func (c *attachmentCapture) noteFolder(items []noteData, talkerHash string) string {
	var found []string
	seen := map[string]bool{}
	for _, item := range items {
		for _, sum := range []string{item.FullMD5, item.ThumbMD5} {
			for _, candidate := range c.byMD5[strings.ToLower(strings.TrimSpace(sum))] {
				if folder, _ := recFolder(c.paths[candidate.ID]); folder != "" && !seen[folder] {
					seen[folder] = true
					found = append(found, folder)
				}
			}
		}
	}
	sort.Strings(found)
	for _, folder := range found {
		if strings.HasPrefix(folder, "attach/"+talkerHash+"/") {
			return folder
		}
	}
	if len(found) > 0 {
		return found[0]
	}
	return ""
}

// linkNoteFile links a note's file to its conversation the way a message's
// own attachment is linked: deletion cutoffs keep or drop packs by it.
func (c *attachmentCapture) linkNoteFile(item *archive.Attachment, conversation string, when int64) *archive.Attachment {
	inferAttachmentType(item)
	linkAttachment(item, conversation, when)
	return item
}
