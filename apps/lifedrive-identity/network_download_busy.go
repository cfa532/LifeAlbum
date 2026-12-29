package main

import (
	"context"
	"errors"
	"log"
	"os"
	"time"

	"github.com/hirochachacha/go-smb2"
)

// These are explicit capacity/file-lock refusals, not missing files, changed
// content, permission failures or a broken connection. Retrying a buffered read
// at the same offset cannot duplicate bytes in the browser's download.
func networkDownloadBusy(err error) bool {
	if errors.Is(err, errNetworkBusy) {
		return true
	}
	var response *smb2.ResponseError
	if !errors.As(err, &response) {
		return false
	}
	switch response.Code {
	case 0x80000011, // STATUS_DEVICE_BUSY
		0xc0000043, // STATUS_SHARING_VIOLATION
		0xc0000054, // STATUS_FILE_LOCK_CONFLICT
		0xc0000055, // STATUS_LOCK_NOT_GRANTED
		0xc00000bf, // STATUS_NETWORK_BUSY
		0xc0000205, // STATUS_INSUFF_SERVER_RESOURCES
		0xc0000708: // STATUS_RESOURCE_IN_USE
		return true
	}
	return false
}

func retryNetworkDownloadBusy(ctx context.Context, check func() error, work func() error) error {
	for attempt := 0; ; attempt++ {
		if err := ctx.Err(); err != nil {
			return err
		}
		if check != nil {
			if err := check(); err != nil {
				return err
			}
		}
		err := work()
		if err == nil || attempt >= 6 || !networkDownloadBusy(err) {
			return err
		}
		// Six waits total 7.75 seconds, below the download's idle deadline.
		timer := time.NewTimer(min(250*time.Millisecond<<attempt, 2*time.Second))
		select {
		case <-ctx.Done():
			timer.Stop()
			return ctx.Err()
		case <-timer.C:
		}
	}
}

// A resumed request may arrive before the old connection has released its
// stream slot. Wait for that slot instead of immediately failing the resume.
func (s *service) acquireNetworkDownload(ctx context.Context, ticket string, stream *downloadStream) (*networkDownload, error) {
	var d *networkDownload
	err := retryNetworkDownloadBusy(ctx, nil, func() error {
		s.mu.Lock()
		defer s.mu.Unlock()
		d = s.networkDownloads[digest(ticket)]
		if d == nil || d.expires <= now() {
			return errors.New("download unavailable")
		}
		if err := s.allowNetworkDownload(d); err != nil {
			return err
		}
		stream.downloader, stream.download = d.downloader(), d
		if !s.admitDownloadStream(stream) {
			return errNetworkBusy
		}
		d.streams++
		return nil
	})
	return d, err
}

// One share-link download stream: one HTTP request and the SMB session it
// reads through. cancel cuts it when a newcomer needs its session.
type downloadStream struct {
	downloader string // the visitor's viewer token, or the owner's device
	download   *networkDownload
	cancel     context.CancelFunc
}

// The drive's download sessions are divided among the visitors downloading.
// One alone may use all of them; when they are all in use, a visitor below
// an equal share (at least one stream each) takes a session from the visitor
// furthest above it, whose cut stream resumes from where it stopped when
// there is room again. A visitor at or above an equal share waits. Holds s.mu.
func (s *service) admitDownloadStream(stream *downloadStream) bool {
	if s.downloadStreams == nil {
		s.downloadStreams = map[*downloadStream]bool{}
	}
	held := map[string]int{stream.downloader: 0}
	for other := range s.downloadStreams {
		held[other.downloader]++
	}
	if len(s.downloadStreams) >= maxNetworkDownloadSessions {
		share := max(1, maxNetworkDownloadSessions/len(held))
		if held[stream.downloader] >= share {
			return false
		}
		heaviest := ""
		for downloader, count := range held {
			if count > share && (heaviest == "" || count > held[heaviest]) {
				heaviest = downloader
			}
		}
		if heaviest == "" {
			return false
		}
		for other := range s.downloadStreams {
			if other.downloader == heaviest {
				other.cancel()
				delete(s.downloadStreams, other)
				log.Printf("download stream cut to share sessions: downloaders=%d held=%d share=%d", len(held), held[heaviest], share)
				break
			}
		}
	}
	s.downloadStreams[stream] = true
	return true
}

// A new download is refused as busy only when every session already serves a
// different visitor, one stream each, so there is nothing left to divide.
// Holds s.mu.
func (s *service) networkDownloadsFull(downloader string) bool {
	others := map[string]bool{}
	for stream := range s.downloadStreams {
		if stream.downloader == downloader {
			return false
		}
		others[stream.downloader] = true
	}
	return len(others) >= maxNetworkDownloadSessions
}

type downloadSMBFile struct {
	*smb2.File
	tree smbTree
}

// Share-link downloads do not mark the share as in foreground use. A bulk
// download reads continuously for hours, so marking it held every shared-drive
// cover for as long as it ran; covers yield only to a household member's own
// reads (networkSMB).
func (f downloadSMBFile) ReadAt(b []byte, off int64) (n int, err error) {
	err = f.tree.retry(func() error {
		n, err = f.File.ReadAt(b, off)
		return err
	})
	return n, err
}

func (f downloadSMBFile) Stat() (info os.FileInfo, err error) {
	err = f.tree.retry(func() error {
		info, err = f.File.Stat()
		return err
	})
	return info, err
}
