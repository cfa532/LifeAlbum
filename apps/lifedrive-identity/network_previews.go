package main

import (
	"errors"
	"io"

	"github.com/hirochachacha/go-smb2"
)

// A shared drive's thumbnail comes from the same engine and disk cache as a
// personal file's (thumbnails.go). FFmpeg reads bounded ranges through the
// private loopback bridge; the original stays on SMB and is never staged whole.
// A format the engine cannot decode answers "unavailable" and the client uses
// its own decoder.
func networkPreview(thumbs *posterCache, key string, file *smb2.File, remote, version string) (any, error) {
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || networkVersion(info) != version {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	format, image := thumbnailFormat(remote)
	if format == "" || !thumbs.canMake(format, image) || (image && info.Size() > posterImageBudget) {
		return map[string]any{"status": "unavailable"}, nil
	}
	data, err := thumbs.build(posterJob{key: key, format: format, size: info.Size(), image: image,
		read: func(start, count int64) ([]byte, error) {
			data := make([]byte, int(count))
			n, e := file.ReadAt(data, start)
			if errors.Is(e, io.EOF) {
				e = nil
			}
			return data[:n], e
		}})
	if err != nil {
		return map[string]any{"status": "unavailable"}, nil
	}
	after, err := file.Stat()
	if err != nil || networkVersion(after) != version {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	return thumbnailReply(data), nil
}
