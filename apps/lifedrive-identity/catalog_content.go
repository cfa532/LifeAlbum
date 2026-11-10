package main

import (
	"context"
	"errors"
	"fmt"
	"io"
	"net/http"
	"time"
)

// Catalog file bytes are read from Leither's own HTTP gateway on the loopback
// upstream. Leither refuses a household session that opens "ipfs/<cid>" over
// RPC (1101 Permission denied, V0.24.27), while its gateway serves any local
// content by CID with byte ranges. Authorization happens before this call:
// the caller has resolved the CID from the user's own catalog.
func (rt *runtime) readContent(cid string, start int64, count int64) ([]byte, error) {
	return rt.readContentContext(context.Background(), cid, start, count)
}

// readContentContext is readContent stopped early when ctx ends.
func (rt *runtime) readContentContext(ctx context.Context, cid string, start int64, count int64) ([]byte, error) {
	if !validSharedCID(cid) || start < 0 || count <= 0 {
		return nil, errors.New("invalid content range")
	}
	req, err := http.NewRequestWithContext(ctx, "GET", localLeitherOrigin+"/ipfs/"+cid, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Range", fmt.Sprintf("bytes=%d-%d", start, start+count-1))
	resp, err := rt.localHTTPClient(60 * time.Second).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode != http.StatusPartialContent {
		return nil, fmt.Errorf("content read failed: %d", resp.StatusCode)
	}
	var first int64
	if _, err := fmt.Sscanf(resp.Header.Get("Content-Range"), "bytes %d-", &first); err != nil || first != start {
		return nil, errors.New("content read returned another range")
	}
	return io.ReadAll(io.LimitReader(resp.Body, count))
}
