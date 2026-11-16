package main

import (
	"bytes"
	"context"
	"encoding/base64"
	"encoding/json"
	"errors"
	"fmt"
	"net/http"
	"sync"
	"time"

	"github.com/fasthttp/websocket"
	"github.com/hprose/hprose-golang/v3/rpc/core"
	rpcws "github.com/hprose/hprose-golang/v3/rpc/websocket"
)

// Leither's InitStubByUrl connects to /ws3/. Only these two operations are
// exposed, plus connection cleanup, on the fixed loopback listener. Clients
// cannot choose a destination or invoke private authority methods.
func (s *service) householdRPC() http.Handler {
	rpcws.RegisterHandler()
	rpc := core.NewService()
	rpc.MaxRequestLength = binaryChunkMaxSize + 1024*1024
	slots := make(chan struct{}, 8)
	rpc.AddFunction(func() (string, error) {
		value, err := json.Marshal(map[string]any{"node_id": s.cfg.NodeID, "app_id": s.cfg.AppID, "transport_key": base64.RawURLEncoding.EncodeToString(s.tunnelKey.PublicKey().Bytes()), "browser_pairing": 1, "browser_idle_seconds": browserSessionIdleSeconds})
		return string(value), err
	}, "HouseholdInfo")
	// The DNS-01 values of a certificate issuance in progress (node_domain.go). The
	// registrar reads them through node_dns_challenge; they are public, since they
	// are published in DNS.
	rpc.AddFunction(func() (string, error) {
		values := s.nodeDomainChallenge()
		if values == nil {
			values = []string{}
		}
		data, err := json.Marshal(map[string]any{"node_id": s.cfg.NodeID, "name": nodeDomainName(s.cfg.NodeID), "values": values})
		return string(data), err
	}, "HouseholdNodeDomain")
	rpc.AddFunction(func(token, viewer, passwordHash string) (string, error) {
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		s.mu.Lock()
		defer s.mu.Unlock()
		result, err := s.openManagedShare(token, viewer, passwordHash)
		if err != nil {
			result = map[string]any{"share_error": err.Error()}
		}
		data, err := json.Marshal(result)
		return string(data), err
	}, "HouseholdShareOpen")
	rpc.AddFunction(func(packet string) (string, error) {
		if len(packet) == 0 || len(packet) > 16384 {
			return "", errors.New("invalid share request size")
		}
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		data, err := json.Marshal(s.networkShare(packet))
		return string(data), err
	}, "HouseholdNetworkShare")

	// InitStubByUrl does not expose Client.Close. HouseholdClose releases each
	// completed MApp call. Abandoned connections close after 90 seconds of
	// inactivity, while active file chunks reuse the same connection.
	var idle sync.Map
	touch := func(ctx context.Context) {
		if c := core.GetServiceContext(ctx); c != nil {
			conn, _ := c.Items().Get("conn")
			if timer, ok := idle.Load(conn); ok {
				timer.(*time.Timer).Reset(90 * time.Second)
			}
		}
	}
	rpc.AddFunction(func(ctx context.Context, packet string) (string, error) {
		touch(ctx)
		defer touch(ctx)
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		if len(packet) == 0 || len(packet) > 9*1024*1024 {
			return "", errors.New("invalid household request size")
		}
		ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
		defer cancel()
		request, err := http.NewRequestWithContext(ctx, "POST", "http://localhost/v1/sealed", bytes.NewBufferString(packet))
		if err != nil {
			return "", err
		}
		response := &transportResponse{header: make(http.Header)}
		s.sealed(response, request)
		if !json.Valid(response.Body.Bytes()) {
			return "", errors.New("invalid household request")
		}
		return response.Body.String(), nil
	}, "HouseholdRequest")
	// The same sealed request with its chunk delivered as a binary argument
	// rather than base64 inside the packet; see plainChunkKey.
	rpc.AddFunction(func(ctx context.Context, packet string, chunk []byte) (string, error) {
		touch(ctx)
		defer touch(ctx)
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		if len(packet) == 0 || len(packet) > 64*1024 || len(chunk) == 0 || len(chunk) > binaryChunkMaxSize {
			return "", errors.New("invalid household request size")
		}
		ctx, cancel := context.WithTimeout(ctx, 60*time.Second)
		defer cancel()
		request, err := http.NewRequestWithContext(context.WithValue(ctx, plainChunkKey{}, chunk), "POST", "http://localhost/v1/sealed", bytes.NewBufferString(packet))
		if err != nil {
			return "", err
		}
		response := &transportResponse{header: make(http.Header)}
		s.sealed(response, request)
		if !json.Valid(response.Body.Bytes()) {
			return "", errors.New("invalid household request")
		}
		return response.Body.String(), nil
	}, "HouseholdChunk")
	rpc.AddFunction(func(ctx context.Context, token string, offset int64) (string, error) {
		touch(ctx)
		defer touch(ctx)
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		if len(token) != 43 || offset < 0 {
			return "", errors.New("invalid file request")
		}
		// The ticket is checked under the lock, the bytes are read without it.
		// Every chunk of every file went through here holding the one lock the
		// whole service shares, so reading a video was the service's way of
		// stopping anything else from happening.
		s.mu.Lock()
		ticket, ok := s.tickets[digest(token)]
		account := s.state.Users[ticket.UserID]
		refused := s.fatal || !ok || ticket.Expires < now() || account == nil || ticket.Generation != account.ContentGeneration || account.State != "active" || !active(account.Devices[ticket.DeviceID])
		var owner *user
		if !refused {
			var err error
			owner, err = storageUser(account, ticket.Area)
			refused = err != nil || s.fatal || account.State != "active" || !active(account.Devices[ticket.DeviceID])
		}
		s.mu.Unlock()
		if refused {
			return "", errors.New("file access refused or expired")
		}
		part, err := s.readStoredFile(owner, ticket.UserID, ticket.Area, "file_read", map[string]string{"path": ticket.Path, "content_id": ticket.CID, "start": fmt.Sprint(offset), "count": "524288"})
		if err != nil {
			return "", err
		}
		result, err := json.Marshal(map[string]any{"success": true, "bytes": part["bytes"], "eof": part["eof"]})
		return string(result), err
	}, "HouseholdFile")
	// A visitor's delivery over an upload link, forwarded by the MApp. The link
	// is re-validated on every call; see link_uploads.go.
	rpc.AddFunction(func(ctx context.Context, packet string) (string, error) {
		touch(ctx)
		defer touch(ctx)
		select {
		case slots <- struct{}{}:
		default:
			return "", errors.New("household service busy")
		}
		defer func() { <-slots }()
		if len(packet) == 0 || len(packet) > 9*1024*1024 {
			return "", errors.New("invalid upload request size")
		}
		data, err := json.Marshal(s.linkUpload(packet))
		return string(data), err
	}, "HouseholdLinkUpload")
	// The MApp defers this operation after receiving its result. Closing the
	// socket intentionally returns EOF to that cleanup call, which is ignored.
	rpc.AddFunction(func(ctx context.Context) error {
		c := core.GetServiceContext(ctx)
		if c == nil {
			return errors.New("WebSocket required")
		}
		value, _ := c.Items().Get("conn")
		conn, ok := value.(*websocket.Conn)
		if !ok {
			return errors.New("WebSocket required")
		}
		return conn.Close()
	}, "HouseholdClose")
	handler := rpc.GetHandler("websocket").(*rpcws.Handler)
	handler.OnAccept = func(conn *websocket.Conn) *websocket.Conn {
		conn.SetReadLimit(int64(rpc.MaxRequestLength + 4))
		idle.Store(conn, time.AfterFunc(90*time.Second, func() { _ = conn.Close() }))
		return conn
	}
	handler.OnClose = func(conn *websocket.Conn) {
		if timer, ok := idle.LoadAndDelete(conn); ok {
			timer.(*time.Timer).Stop()
		}
	}
	connections := make(chan struct{}, 64)
	return http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		// This endpoint is for the local MApp, never a browser connection.
		if r.Header.Get("Origin") != "" {
			http.Error(w, "origin refused", http.StatusForbidden)
			return
		}
		select {
		case connections <- struct{}{}:
		default:
			http.Error(w, "household service busy", http.StatusServiceUnavailable)
			return
		}
		defer func() { <-connections }()
		handler.ServeHTTP(w, r)
	})
}
