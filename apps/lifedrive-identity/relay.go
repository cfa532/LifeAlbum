package main

import (
	"bytes"
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// Only encrypted API envelopes and bounded file-ticket requests cross this
// private mailbox. Atomic rename publishes each request/response. The queue
// and worker count are bounded; stale files are removed after abandoned calls.
func (s *service) relay(ctx context.Context) error {
	dir := filepath.Join(s.cfg.LeitherRoot, ".lifedrive-household", "relay")
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	slots := make(chan struct{}, 8)
	go func() {
		ticker := time.NewTicker(20 * time.Millisecond)
		defer ticker.Stop()
		for {
			select {
			case <-ctx.Done():
				return
			case <-ticker.C:
			}
			entries, err := os.ReadDir(dir)
			if err != nil {
				continue
			}
			for _, entry := range entries {
				if entry.IsDir() || !strings.HasPrefix(entry.Name(), "request-") {
					continue
				}
				info, err := entry.Info()
				if err != nil {
					continue
				}
				path := filepath.Join(dir, entry.Name())
				if time.Since(info.ModTime()) > 2*time.Minute {
					os.Remove(path)
					continue
				}
				if !strings.HasSuffix(path, ".request") {
					continue
				}
				select {
				case slots <- struct{}{}:
				default:
					continue
				}
				working := strings.TrimSuffix(path, ".request") + ".working"
				if os.Rename(path, working) != nil {
					<-slots
					continue
				}
				go func(working string) {
					defer func() { <-slots; os.Remove(working) }()
					s.relayOne(ctx, working, strings.TrimSuffix(working, ".working")+".reply")
				}(working)
			}
		}
	}()
	return nil
}
func (s *service) relayOne(ctx context.Context, path, output string) {
	file, err := os.Open(path)
	if err != nil {
		return
	}
	raw, err := io.ReadAll(io.LimitReader(file, 10*1024*1024+1))
	file.Close()
	if err != nil || len(raw) > 10*1024*1024 {
		return
	}
	var input struct {
		Kind   string `json:"kind"`
		Packet string `json:"packet"`
		Ticket string `json:"ticket"`
		Offset int64  `json:"offset"`
	}
	if json.Unmarshal(raw, &input) != nil {
		return
	}
	var result any = map[string]any{"success": false}
	if input.Kind == "sealed" {
		request, _ := http.NewRequestWithContext(ctx, "POST", "http://localhost/v1/sealed", bytes.NewBufferString(input.Packet))
		response := &transportResponse{header: make(http.Header)}
		s.sealed(response, request)
		if json.Unmarshal(response.Body.Bytes(), &result) != nil {
			result = map[string]any{"success": false}
		}
	} else if input.Kind == "file" && len(input.Ticket) == 43 && input.Offset >= 0 {
		s.mu.Lock()
		ticket, ok := s.tickets[digest(input.Ticket)]
		user := s.state.Users[ticket.UserID]
		if !s.fatal && ok && ticket.Expires >= now() && user != nil && user.State == "active" && active(user.Devices[ticket.DeviceID]) {
			part, e := s.runtime.entry(user, "file_read", map[string]string{"path": ticket.Path, "start": fmt.Sprint(input.Offset), "count": "524288"}, nil)
			if e == nil {
				result = map[string]any{"success": true, "bytes": part["bytes"], "eof": part["eof"]}
			}
		}
		s.mu.Unlock()
	}
	_ = atomicJSON(output, result)
}
