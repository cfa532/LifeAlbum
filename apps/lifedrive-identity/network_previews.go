package main

import (
	"errors"
	"io"
	"sync"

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
			n, e := readAtParallel(file, data, start)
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

// networkPreviews answers several files of one share at once over a single SMB session, each as
// network.preview would, in the order asked, with up to four being made at the same time. A file
// that cannot be opened or has changed answers "unavailable" and never fails the rest.
func networkPreviews(share *smb2.Share, n networkDrive, thumbs *posterCache, v map[string]string) (any, error) {
	items, err := parseThumbnailRequests(v["items"])
	if err != nil {
		return nil, err
	}
	results := make([]map[string]any, len(items))
	slots := make(chan struct{}, 4)
	var wg sync.WaitGroup
	for i, item := range items {
		slots <- struct{}{}
		wg.Add(1)
		go func() {
			defer wg.Done()
			defer func() { <-slots }()
			results[i] = map[string]any{"path": item.Path, "status": "unavailable"}
			key := networkThumbnailKey(n.UserID, n.ID, item.Path, item.Version)
			if data, ok := thumbs.cached(key); ok {
				for k, value := range thumbnailReply(data) {
					results[i][k] = value
				}
				return
			}
			remote, err := networkPath(item.Path)
			if err != nil || remote == "." {
				return
			}
			file, err := openNetworkFile(share, remote)
			if err != nil {
				return
			}
			defer file.Close()
			if reply, err := networkPreview(thumbs, key, file, remote, item.Version); err == nil {
				if row, ok := reply.(map[string]any); ok {
					for k, value := range row {
						results[i][k] = value
					}
				}
			}
		}()
	}
	wg.Wait()
	return map[string]any{"thumbnails": results}, nil
}
