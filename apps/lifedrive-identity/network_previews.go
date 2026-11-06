package main

import (
	"context"
	"errors"
	"io"
	"time"
)

// dispatch holds s.mu. Cached covers and queue replies perform no SMB I/O, so
// a missing thumbnail cannot occupy Leither's sole application invocation.
func (s *service) networkPreview(n networkDrive, password, filePath, version string) map[string]any {
	thumbs := s.runtime.thumbnails()
	key := networkThumbnailKey(n.UserID, n.ID, filePath, version)
	if data, ok := thumbs.cached(key); ok {
		return thumbnailReply(data)
	}
	remote, err := networkPath(filePath)
	format, image := thumbnailFormat(filePath)
	if err != nil || remote == "." || version == "" || format == "" || !thumbs.canMake(format, image) {
		return map[string]any{"status": "unavailable"}
	}
	answer := map[string]any{"status": "pending", "retry_after": 3}
	thumbs.mu.Lock()
	defer thumbs.mu.Unlock()
	if retry, exists := thumbs.active[key]; exists {
		if retry.IsZero() {
			return answer
		}
		if time.Now().Before(retry) {
			return map[string]any{"status": "unavailable", "retry_after": int(time.Until(retry).Seconds()) + 1}
		}
		delete(thumbs.active, key)
	}
	for old, retry := range thumbs.active {
		if !retry.IsZero() && time.Now().After(retry) {
			delete(thumbs.active, old)
		}
	}
	if len(thumbs.active) >= 1024 {
		return map[string]any{"status": "unavailable", "retry_after": 60}
	}
	job := posterJob{key: key, format: format, image: image,
		generate: func() ([]byte, int64, error) {
			return generateNetworkThumbnail(thumbs, n, password, remote, version, format, image)
		},
		save: func(data []byte) error {
			s.mu.Lock()
			defer s.mu.Unlock()
			current, owner := s.state.NetworkDrives[n.ID], s.state.Users[n.UserID]
			if s.fatal || current == nil || owner == nil || owner.State != "active" ||
				networkShareBinding(current) != networkShareBinding(&n) || current.AddedAt != n.AddedAt {
				return errors.New("Network drive was disconnected.")
			}
			// Save under the same lock as connection removal, so a completed job
			// cannot restore a thumbnail after that connection was forgotten.
			return thumbs.save(key, data)
		},
	}
	select {
	case thumbs.networkJobs <- job:
		thumbs.active[key] = time.Time{}
	default:
		answer["retry_after"] = 10
	}
	return answer
}

// One bounded worker owns the session and file until generation and validation
// finish. Foreground reads use their own SMB connection and never wait for it.
func generateNetworkThumbnail(thumbs *posterCache, n networkDrive, password, remote, version, format string, image bool) ([]byte, int64, error) {
	ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
	defer cancel()
	session, closeSession, err := connectNetworkSMB(ctx, n, password)
	if err != nil {
		return nil, 0, err
	}
	defer closeSession()
	share, err := session.Mount(n.Share)
	if err != nil {
		return nil, 0, err
	}
	share = share.WithContext(ctx)
	defer share.Umount()
	file, err := openNetworkFile(share, remote)
	if err != nil {
		return nil, 0, err
	}
	defer file.Close()
	info, err := file.Stat()
	if err != nil || !info.Mode().IsRegular() || networkVersion(info) != version || (image && info.Size() > posterImageBudget) {
		return nil, 0, errors.New("The file changed or cannot be previewed.")
	}
	data, read, err := thumbs.generate(posterJob{format: format, size: info.Size(), image: image,
		read: func(start, count int64) ([]byte, error) {
			bytes := make([]byte, int(count))
			countRead, err := readAtParallel(file, bytes, start)
			if errors.Is(err, io.EOF) {
				err = nil
			}
			return bytes[:countRead], err
		},
	})
	if err != nil {
		return nil, read, err
	}
	after, err := file.Stat()
	if err != nil || networkVersion(after) != version {
		return nil, read, errors.New("The file changed. Refresh the folder and download again.")
	}
	return data, read, nil
}

func (s *service) networkPreviews(n networkDrive, password string, v map[string]string) (map[string]any, error) {
	items, err := parseThumbnailRequests(v["items"])
	if err != nil {
		return nil, err
	}
	rows := make([]map[string]any, 0, len(items))
	for _, item := range items {
		row := s.networkPreview(n, password, item.Path, item.Version)
		row["path"] = item.Path
		rows = append(rows, row)
	}
	return map[string]any{"thumbnails": rows}, nil
}
