package main

import (
	"encoding/base64"
	"errors"
	"io"
	"os/exec"
	"path"
	"strings"

	"github.com/hirochachacha/go-smb2"
)

// Produce only a small derivative. FFmpeg reads bounded ranges through the
// private loopback bridge; the original stays on SMB and is never staged whole.
func networkPreview(file *smb2.File, remote, version string) (any, error) {
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || networkVersion(info) != version {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	format := map[string]string{".mov": "mov", ".mp4": "mov", ".m4v": "mov", ".mkv": "matroska", ".webm": "matroska", ".avi": "avi", ".jpg": "jpeg_pipe", ".jpeg": "jpeg_pipe", ".png": "png_pipe", ".webp": "webp_pipe", ".gif": "gif", ".tif": "tiff_pipe", ".tiff": "tiff_pipe"}[strings.ToLower(path.Ext(remote))]
	ffmpeg, err := exec.LookPath("ffmpeg")
	if format == "" || err != nil {
		return map[string]any{"status": "unavailable"}, nil
	}
	cache := &posterCache{ffmpeg: ffmpeg, read: func(_ string, start, count int64) ([]byte, error) {
		data := make([]byte, int(count))
		n, e := file.ReadAt(data, start)
		if errors.Is(e, io.EOF) {
			e = nil
		}
		return data[:n], e
	}}
	data, _, err := cache.generate(posterJob{format: format, size: info.Size()})
	if err != nil {
		return map[string]any{"status": "unavailable"}, nil
	}
	after, err := file.Stat()
	if err != nil || networkVersion(after) != version {
		return nil, errors.New("The file changed. Refresh the folder and download again.")
	}
	return map[string]any{"status": "ready", "data": base64.StdEncoding.EncodeToString(data)}, nil
}
