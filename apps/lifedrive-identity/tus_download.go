package main

import (
	"context"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

// Network-drive downloads leave the node through its tus-server, the companion
// upload service that already listens on a public port. It reads the stream
// from this service's loopback /v1/network-download route, so no certificate
// and no additional port are needed. Without a tus-server that carries the
// route, network-drive sharing is switched off rather than offered and failing.
var tusFallbackPorts = []int{8010, 3000}

const tusProbeInterval = 20 * time.Second

// Any listener can answer /health, so a port counts only when it also serves
// the route that proves it carries the LifeDrive download proxy.
func probeTusPort(port int) bool {
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Second)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodGet, fmt.Sprintf("http://127.0.0.1:%d/lifedrive/ready", port), nil)
	if err != nil {
		return false
	}
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return false
	}
	defer response.Body.Close()
	var ready struct {
		Download int `json:"lifedrive_network_download"`
	}
	return response.StatusCode == 200 && json.NewDecoder(io.LimitReader(response.Body, 1024)).Decode(&ready) == nil && ready.Download == 1
}

// A dTweet installation records its upload port beside Leither; other
// installations use the usual ports.
func (s *service) tusCandidates() []int {
	var ports []int
	if raw, err := os.ReadFile(filepath.Join(s.cfg.LeitherRoot, "tus-server", "port")); err == nil {
		if port, err := strconv.Atoi(strings.TrimSpace(string(raw))); err == nil && port > 0 && port < 65536 {
			ports = append(ports, port)
		}
	}
	return append(ports, tusFallbackPorts...)
}

// Probing runs here, never under s.mu, so a slow or absent tus-server cannot
// stall requests; network.list and share creation read the last result.
func (s *service) tusWatcher() {
	for {
		found := 0
		for _, port := range s.tusCandidates() {
			if probeTusPort(port) {
				found = port
				break
			}
		}
		s.tusPort.Store(int32(found))
		time.Sleep(tusProbeInterval)
	}
}
