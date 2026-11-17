package main

import (
	"crypto/tls"
	"errors"
	"fmt"
	"log"
	"net"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"time"
)

// The download relay streams drive and network-drive download tickets (Files and
// Backups ZIPs, one file as itself, network-share tickets) out of the node over
// HTTPS on TCP 8443, or the owner's download_https_port: files and ZIP64s of any
// size, resumable. It is the one public
// port besides Leither's that the transfer rules allow (AGENTS.md), and only on a
// node with its own certificate; without one it stays off and clients use bounded
// reads over the Leither port. It is a separate listener so it never exposes the
// identity/RPC routes. It replaces dTweet's tus-server route on 8010 and the
// separate lifedrive-download-https listener that sat in front of it.
const (
	relayDefaultPort = 8443
	relayDefaultCert = "/etc/lifedrive-download-https/tls/cert.pem"
	relayDefaultKey  = "/etc/lifedrive-download-https/tls/key.pem"
	relayRetry       = 20 * time.Second
)

func orDefault(value, fallback string) string {
	if value == "" {
		return fallback
	}
	return value
}

// The certificate pair, chosen on every handshake from the first source present:
// the config's own pair, this node's lepan.org certificate (node_domain.go), then
// the legacy /etc pair kept by a certificate timer. A pair is loaded again when
// its files change; one caught between its key and certificate being replaced
// keeps the pair already loaded, and connections already open keep theirs.
type relayCertificate struct {
	sources func() (certFile, keyFile string)
	mu      sync.Mutex
	stamp   string
	current *tls.Certificate
}

func (s *service) relayCertificateSources() (string, string) {
	if s.cfg.DownloadHTTPSCert != "" {
		return s.cfg.DownloadHTTPSCert, orDefault(s.cfg.DownloadHTTPSKey, relayDefaultKey)
	}
	domain := s.nodeDomainDir()
	if _, err := os.Stat(filepath.Join(domain, "cert.pem")); err == nil {
		return filepath.Join(domain, "cert.pem"), filepath.Join(domain, "key.pem")
	}
	return relayDefaultCert, relayDefaultKey
}

func (c *relayCertificate) get(*tls.ClientHelloInfo) (*tls.Certificate, error) {
	certFile, keyFile := c.sources()
	certInfo, err := os.Stat(certFile)
	if err != nil {
		return nil, err
	}
	keyInfo, err := os.Stat(keyFile)
	if err != nil {
		return nil, err
	}
	stamp := certFile + "|" + certInfo.ModTime().String() + "|" + keyInfo.ModTime().String()
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.current == nil || stamp != c.stamp {
		pair, err := tls.LoadX509KeyPair(certFile, keyFile)
		if err != nil {
			if c.current != nil {
				return c.current, nil
			}
			return nil, err
		}
		c.current, c.stamp = &pair, stamp
	}
	return c.current, nil
}

// The relay's TCP port: download_https_port from the config, 8443 when unset
// (validated at start).
func (s *service) downloadHTTPSPort() int {
	if s.cfg.DownloadHTTPSPort == 0 {
		return relayDefaultPort
	}
	return s.cfg.DownloadHTTPSPort
}

// Runs for the life of the service, never under s.mu. The port is opened even
// before a certificate exists, so LePan's registrar can tell whether it is
// reachable from the internet before a certificate is requested for it
// (node_domain.go); a handshake simply fails until there is one. relayPort, which
// issues download tickets and reports drive_downloads, is set only while the port
// is open and a certificate loads, rechecked every 20 seconds, so a certificate
// installed later turns downloads on without a restart.
func (s *service) downloadRelay() {
	port := s.downloadHTTPSPort()
	listen := ":" + strconv.Itoa(port)
	certificate := &relayCertificate{sources: s.relayCertificateSources}
	// Called from the loop and the certificate check; logs each change once.
	var reportMu sync.Mutex
	reported := ""
	report := func(status string) {
		reportMu.Lock()
		defer reportMu.Unlock()
		if status != reported {
			log.Printf("download relay: %s", status)
			reported = status
		}
	}
	for {
		listener, err := net.Listen("tcp", listen)
		if err != nil {
			report("off: " + err.Error())
			time.Sleep(relayRetry)
			continue
		}
		// No write timeout: a folder ZIP may stream for hours; serveDownload keeps
		// its own idle write deadline.
		server := &http.Server{Handler: http.HandlerFunc(s.relayDownload), ReadHeaderTimeout: 10 * time.Second, IdleTimeout: 60 * time.Second, MaxHeaderBytes: 8192,
			TLSConfig: &tls.Config{MinVersion: tls.VersionTLS12, GetCertificate: certificate.get}}
		done := make(chan struct{})
		go func() {
			for {
				if _, err := certificate.get(nil); err != nil {
					s.relayPort.Store(0)
					report(fmt.Sprintf("listening on %s, no usable certificate yet: %v", listen, err))
				} else {
					s.relayPort.Store(int32(port))
					report("listening on " + listen + " (HTTPS)")
				}
				select {
				case <-done:
					return
				case <-time.After(relayRetry):
				}
			}
		}()
		err = server.Serve(tls.NewListener(listener, server.TLSConfig))
		close(done)
		s.relayPort.Store(0)
		if !errors.Is(err, http.ErrServerClosed) {
			report("stopped: " + err.Error())
		}
		time.Sleep(relayRetry)
	}
}

// Only GET and HEAD of /lifedrive/download/<ticket>; the 43-character ticket is the
// capability, rechecked on every request and chunk.
func (s *service) relayDownload(w http.ResponseWriter, r *http.Request) {
	ticket, ok := strings.CutPrefix(r.URL.Path, "/lifedrive/download/")
	if !ok {
		http.NotFound(w, r)
		return
	}
	s.networkDownloadHTTP(w, r, ticket)
}
