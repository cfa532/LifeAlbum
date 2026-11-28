package main

// Media type detection by file header ("magic bytes"). LINE's desktop media
// cache stores files under content-addressed hash names with no extension, so
// the only reliable way to tell a real photo/video from stickers, an encrypted
// .eimg blob, or an internal index file is to read the first bytes.

import "bytes"

// kind is a detected file category with the extension we archive it under.
type kind struct {
	name string // human label, e.g. "JPEG"
	ext  string // archive extension, e.g. ".jpg"
	keep bool   // true for real photos/videos/audio worth archiving
}

// classify inspects a header and returns the detected kind. A header shorter
// than a few bytes, or one matching nothing below, is reported as opaque: that
// covers LINE's encrypted .eimg originals and its internal container blobs,
// which we deliberately do not archive (we cannot decode them without the
// app's in-memory key).
func classify(h []byte) kind {
	switch {
	case len(h) >= 3 && bytes.Equal(h[:3], []byte{0xff, 0xd8, 0xff}):
		return kind{"JPEG", ".jpg", true}
	case len(h) >= 8 && bytes.Equal(h[:8], []byte{0x89, 'P', 'N', 'G', '\r', '\n', 0x1a, '\n'}):
		return kind{"PNG", ".png", true}
	case len(h) >= 6 && (bytes.Equal(h[:6], []byte("GIF87a")) || bytes.Equal(h[:6], []byte("GIF89a"))):
		return kind{"GIF", ".gif", true}
	case len(h) >= 12 && bytes.Equal(h[:4], []byte("RIFF")) && bytes.Equal(h[8:12], []byte("WEBP")):
		return kind{"WEBP", ".webp", true}
	case len(h) >= 12 && bytes.Equal(h[4:8], []byte("ftyp")):
		// ISO-BMFF container: the major brand says whether it is an image,
		// audio (LINE voice messages) or a video.
		switch brand := string(h[8:12]); {
		case isHEIF([]byte(brand)):
			return kind{"HEIC", ".heic", true}
		case brand == "M4A " || brand == "M4B ":
			return kind{"M4A", ".m4a", true}
		case brand == "M4V ":
			return kind{"M4V", ".m4v", true}
		default:
			// isom/mp42/qt/… — a video container.
			return kind{"MP4/MOV", ".mp4", true}
		}
	case len(h) >= 4 && bytes.Equal(h[:4], []byte("OggS")):
		return kind{"OGG", ".ogg", true}
	case len(h) >= 3 && bytes.Equal(h[:3], []byte("ID3")):
		return kind{"MP3", ".mp3", true}
	case len(h) >= 2 && h[0] == 0xff && (h[1]&0xe0) == 0xe0:
		return kind{"MP3", ".mp3", true}
	case len(h) >= 4 && bytes.Equal(h[:4], []byte("%PDF")):
		return kind{"PDF", ".pdf", true}
	default:
		return kind{"opaque", "", false}
	}
}

// isHEIF reports whether an ISO-BMFF major brand is a HEIF/HEIC image brand
// rather than a video. LINE stores some photos as HEIC.
func isHEIF(brand []byte) bool {
	switch string(brand) {
	case "heic", "heix", "heif", "hevc", "mif1", "msf1":
		return true
	}
	return false
}
