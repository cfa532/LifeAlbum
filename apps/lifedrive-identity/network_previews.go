package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"time"

	"github.com/hirochachacha/go-smb2"
)

// What one shared-drive cover amounts to right now, without the wire reply, so
// a folder listing can warm through the same logic a client's preview request
// uses.
type coverState struct {
	status     string
	data       []byte
	retryAfter int
}

// Why a cover is asked for, most urgent first: the screen a client is
// showing, the viewport or page after it, or the server's own folder-order
// prefetch. See coverClaim.
type coverLane int

const (
	laneScreen coverLane = iota
	laneAhead
	laneListing
)

// The re-ask pace for one lane: screen covers re-ask after a second, so they
// appear one by one as they finish and the re-ask keeps them wanted; nothing
// waits on the warmer lanes.
func coverRetryPace(lane coverLane) int {
	switch lane {
	case laneAhead:
		return 5
	case laneListing:
		return 10
	default:
		return 1
	}
}

// dispatch holds s.mu. Cached covers and queue replies perform no SMB I/O, so
// a missing thumbnail cannot occupy Leither's sole application invocation.
func (s *service) networkPreview(n networkDrive, password, requester, filePath, version string) map[string]any {
	return coverRow(s.queueNetworkCover(n, password, filePath, version, coverAsk{lane: laneScreen, asker: requester}))
}

func coverRow(state coverState) map[string]any {
	switch state.status {
	case "ready":
		return thumbnailReply(state.data)
	case "pending":
		return map[string]any{"status": "pending", "retry_after": state.retryAfter}
	default:
		answer := map[string]any{"status": state.status}
		if state.retryAfter > 0 {
			answer["retry_after"] = state.retryAfter
		}
		return answer
	}
}

// queueNetworkCover reports one file's cover state. A cover already queued
// records this ask, which can move it forward; one neither cached, queued,
// running nor backing off after a failure is queued.
func (s *service) queueNetworkCover(n networkDrive, password, filePath, version string, ask coverAsk) coverState {
	thumbs := s.runtime.thumbnails()
	retryPace := coverRetryPace(ask.lane)
	key := networkThumbnailKey(n.UserID, n.ID, filePath, version)
	if data, ok := thumbs.cached(key); ok {
		return coverState{status: "ready", data: data}
	}
	remote, err := networkPath(filePath)
	format, image := thumbnailFormat(filePath)
	if err != nil || remote == "." || version == "" || format == "" || !thumbs.canMake(format, image) {
		return coverState{status: "unavailable"}
	}
	thumbs.mu.Lock()
	defer thumbs.mu.Unlock()
	now := time.Now()
	if claim := thumbs.network[key]; claim != nil {
		thumbs.wantNetworkCover(claim, ask, now)
		return coverState{status: "pending", retryAfter: retryPace}
	}
	if retry, exists := thumbs.active[key]; exists {
		if retry.IsZero() {
			return coverState{status: "pending", retryAfter: retryPace}
		}
		if time.Now().Before(retry) {
			return coverState{status: "unavailable", retryAfter: int(time.Until(retry).Seconds()) + 1}
		}
		delete(thumbs.active, key)
	}
	for old, retry := range thumbs.active {
		if !retry.IsZero() && time.Now().After(retry) {
			delete(thumbs.active, old)
		}
	}
	if ask.lane == laneListing && len(thumbs.network) >= coverListingMax {
		if thumbs.pruneNetworkCovers(now); len(thumbs.network) >= coverListingMax {
			return coverState{status: "pending", retryAfter: retryPace}
		}
	}
	if len(thumbs.active)+len(thumbs.network) >= 1024 {
		return coverState{status: "unavailable", retryAfter: 60}
	}
	job := posterJob{key: key, format: format, image: image,
		generate: func() ([]byte, int64, error) {
			return s.generateNetworkThumbnail(thumbs, n, password, remote, version, format, image)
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
	claim := &coverClaim{job: job}
	thumbs.wantNetworkCover(claim, ask, now)
	thumbs.network[key] = claim
	thumbs.wakeNetwork()
	return coverState{status: "pending", retryAfter: retryPace}
}

// warmNetworkPreviews queues covers for a whole folder listing, in listing
// order, on the lane behind everything a client names -- clients sort their
// own way, so their requests are the order that matters and the listing is
// only a slow prediction of what nothing else covered. Videos stay out: their
// posters decode frames and would hold the workers for minutes on a folder of
// clips. Nothing here performs SMB I/O or holds s.mu; the queue's bound and
// the workers pace it, and every job rechecks the connection before saving.
func (s *service) warmNetworkPreviews(n networkDrive, password, requester string, entries []map[string]any) {
	// A device looks at one folder at a time: opening this one withdraws the
	// covers still queued for the folder it listed before, on any drive.
	key := requester + "\x00listing"
	ask := coverAsk{lane: laneListing, key: key, epoch: s.runtime.thumbnails().nextCoverEpoch(key)}
	for _, row := range entries {
		name, ok := row["name"].(string)
		if !ok || row["folder"] == true {
			continue
		}
		if _, image := thumbnailFormat(name); !image {
			continue
		}
		path, version := fmt.Sprint(row["path"]), fmt.Sprint(row["version"])
		if path == "" || version == "" {
			continue
		}
		s.queueNetworkCover(n, password, path, version, ask)
	}
}

// One background cover on a pooled session. Workers once dialed a session per
// job, which put hundreds of sign-in rounds on the share while a folder's
// covers were made; they now take an idle pooled session and return it, so
// the next job reuses it. Each job still opens its own file handle and
// version-checks it, and a failed reused session is retried once on a fresh
// connection, exactly as a read is.
func (s *service) generateNetworkThumbnail(thumbs *posterCache, n networkDrive, password, remote, version, format string, image bool) ([]byte, int64, error) {
	for attempt := 0; ; attempt++ {
		ctx, cancel := context.WithTimeout(context.Background(), 25*time.Second)
		entry, fresh, err := s.smb.acquire(ctx, n, password)
		if err != nil {
			cancel()
			return nil, 0, err
		}
		data, read, opErr := networkCoverOnShare(thumbs, entry.share.WithContext(ctx), remote, version, format, image)
		cancel()
		s.smb.release(entry)
		if opErr == nil || fresh || attempt > 0 {
			return data, read, opErr
		}
		s.smb.evictEntry(entry)
	}
}

func networkCoverOnShare(thumbs *posterCache, share *smb2.Share, remote, version, format string, image bool) ([]byte, int64, error) {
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

// networkPreviews answers a client's covers in the order asked. A paged
// client sends its whole current page in its own display order and names the
// page, so the node makes exactly that page first and drops the previous
// page's unfinished covers when the page changes. A warm request (`warm=1`)
// carries the viewport or page after the one on screen: it ranks behind the
// screen's own covers, and each one replaces the requester's previous ahead
// window, so after a fast scroll the node works ahead of where the reader is,
// not where they were.
func (s *service) networkPreviews(n networkDrive, password, requester string, v map[string]string) (map[string]any, error) {
	items, err := parseThumbnailRequests(v["items"])
	if err != nil {
		return nil, err
	}
	lane := laneScreen
	if v["warm"] == "1" {
		lane = laneAhead
	}
	retryPace := coverRetryPace(lane)
	ask := coverAsk{lane: lane, asker: requester}
	if lane == laneAhead {
		ask.key = n.ID + "\x00" + requester + "\x00ahead"
		ask.epoch = s.runtime.thumbnails().nextCoverEpoch(ask.key)
	} else if pageID := v["page_id"]; pageID != "" && requester != "" {
		ask.key = n.ID + "\x00" + requester
		ask.epoch = s.runtime.thumbnails().bumpCoverPage(ask.key, pageID)
	}
	rows := make([]map[string]any, 0, len(items))
	sent := 0
	for _, item := range items {
		state := s.queueNetworkCover(n, password, item.Path, item.Version, ask)
		if state.status == "ready" {
			if lane == laneAhead {
				// Nobody waits on a warm answer; sending made covers back would
				// only fill the envelope with bytes the asker discards.
				state = coverState{status: "pending", retryAfter: retryPace}
			} else if size := (len(state.data)+2)/3*4 + 64; sent+size > thumbnailReplyBudget {
				// One answer stays inside the household envelope's bound even
				// when every cover on the page is already made; past the budget
				// the rest answer pending and one cheap retry picks them up.
				state = coverState{status: "pending", retryAfter: retryPace}
			} else {
				sent += size
			}
		}
		row := coverRow(state)
		row["path"] = item.Path
		rows = append(rows, row)
	}
	return map[string]any{"thumbnails": rows}, nil
}
