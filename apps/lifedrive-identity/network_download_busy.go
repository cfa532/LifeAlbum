package main

import (
	"context"
	"errors"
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
func (s *service) acquireNetworkDownload(ctx context.Context, ticket string) (*networkDownload, error) {
	var d *networkDownload
	err := retryNetworkDownloadBusy(ctx, nil, func() error {
		s.mu.Lock()
		defer s.mu.Unlock()
		d = s.networkDownloads[digest(ticket)]
		if d == nil || d.expires <= now() {
			return errors.New("download unavailable")
		}
		if _, err := s.openManagedShare(d.values["token"], d.values["viewer"], d.values["password_hash"]); err != nil {
			return err
		}
		if d.streams >= maxNetworkDownloadStreams {
			return errNetworkBusy
		}
		d.streams++
		return nil
	})
	return d, err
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
