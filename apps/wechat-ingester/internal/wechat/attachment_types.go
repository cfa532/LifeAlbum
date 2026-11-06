package wechat

import (
	"encoding/xml"
	"mime"
	"path"
	"strings"

	"wechat-ingester/internal/archive"
)

func attachmentMIME(ext string) string {
	switch ext {
	case "ppt":
		return "application/vnd.ms-powerpoint"
	case "pptx":
		return "application/vnd.openxmlformats-officedocument.presentationml.presentation"
	case "pps":
		return "application/vnd.ms-powerpoint"
	case "ppsx":
		return "application/vnd.openxmlformats-officedocument.presentationml.slideshow"
	case "doc":
		return "application/msword"
	case "docx":
		return "application/vnd.openxmlformats-officedocument.wordprocessingml.document"
	case "xls":
		return "application/vnd.ms-excel"
	case "xlsx":
		return "application/vnd.openxmlformats-officedocument.spreadsheetml.sheet"
	}
	value := mime.TypeByExtension("." + ext)
	if i := strings.IndexByte(value, ';'); i >= 0 {
		value = value[:i]
	}
	if value == "" {
		return "application/octet-stream"
	}
	return value
}

func attachmentExtension(ext string) string {
	ext = strings.ToLower(strings.TrimPrefix(strings.TrimSpace(ext), "."))
	if len(ext) == 0 || len(ext) > 16 {
		return ""
	}
	for _, c := range ext {
		if !(c >= 'a' && c <= 'z' || c >= '0' && c <= '9') {
			return ""
		}
	}
	return ext
}

func inferAttachmentType(item *archive.Attachment) {
	if item.Format == "wechat-dat" {
		item.OriginalExtension = "dat"
		item.MIMEType = "application/octet-stream"
		return
	}
	if item.OriginalExtension == "" {
		item.OriginalExtension = attachmentExtension(strings.TrimPrefix(path.Ext(item.Name), "."))
		if item.OriginalExtension == "" {
			item.OriginalExtension = attachmentExtension(item.Format)
		}
	}
	if item.MIMEType == "" {
		item.MIMEType = attachmentMIME(item.OriginalExtension)
	}
}

// WeChat may cache a document under an opaque name. Keep the attachment title
// and original file extension from the file-message metadata, inside encryption.
func fileAttachmentMetadata(body string) (string, string) {
	i := strings.IndexByte(body, '<')
	if i < 0 {
		return "", ""
	}
	var message struct {
		App struct {
			Type  int    `xml:"type"`
			Title string `xml:"title"`
			File  struct {
				Extension string `xml:"fileext"`
			} `xml:"appattach"`
		} `xml:"appmsg"`
	}
	if xml.Unmarshal([]byte(body[i:]), &message) != nil || message.App.Type != 6 {
		return "", ""
	}
	name := path.Base(strings.ReplaceAll(strings.TrimSpace(message.App.Title), "\\", "/"))
	if name == "." || name == "/" {
		name = ""
	}
	ext := attachmentExtension(message.App.File.Extension)
	if ext == "" {
		ext = attachmentExtension(strings.TrimPrefix(path.Ext(name), "."))
	}
	if name != "" && path.Ext(name) == "" && ext != "" {
		name += "." + ext
	}
	return name, ext
}
