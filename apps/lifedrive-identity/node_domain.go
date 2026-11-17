package main

import (
	"bytes"
	"context"
	"crypto/ecdsa"
	"crypto/elliptic"
	"crypto/rand"
	"crypto/sha256"
	"crypto/x509"
	"crypto/x509/pkix"
	"encoding/base32"
	"encoding/json"
	"encoding/pem"
	"errors"
	"fmt"
	"io"
	"log"
	"net/http"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"

	"golang.org/x/crypto/acme"
)

// A node reachable from the internet gets its own name, <label>.drive.lepan.org, and
// its own Let's Encrypt certificate, which the HTTPS download relay serves
// (docs/LEPAN_NODE_DOMAINS.md). The name's A record and the certificate's DNS-01
// TXT record are written by LePan's registrar on AV1, which alone holds the DNS
// credential; it fetches this node's challenge values through Leither's
// node-to-node transport (node_dns_challenge), never from what this request says.
// A node behind a firewall is refused (lifedrive.domain.not_public) and asks again
// later, so it uses no record.
const (
	nodeDomainZone      = "drive.lepan.org"
	nodeDomainRegistrar = "https://gw.lepan.org/node-dns/v1"
	// A home address can change at any time; the record follows within this.
	nodeDomainInterval   = 5 * time.Minute
	nodeDomainNotPublic  = 6 * time.Hour
	nodeDomainQuotaWait  = 24 * time.Hour
	nodeDomainRenewAhead = 30 * 24 * time.Hour
)

// Node IDs are case-sensitive and may hold "_", which DNS folds and certificates
// refuse, so the label is derived: base32 of the first 10 bytes of SHA-256(ID).
func nodeDomainName(nodeID string) string {
	sum := sha256.Sum256([]byte(nodeID))
	label := strings.ToLower(base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString(sum[:10]))
	return label + "." + nodeDomainZone
}

func (s *service) nodeDomainEnabled() bool {
	// A node using its own certificate names itself in lifeDrive.download-https.json.
	return (s.cfg.NodeDomain == nil || *s.cfg.NodeDomain) && s.cfg.DownloadHTTPSCert == ""
}

func (s *service) nodeDomainDir() string { return filepath.Join(s.cfg.StateDir, "node-domain") }

// The challenge values of an issuance in progress, answered to the registrar
// through node_dns_challenge. They are public by design: they go into DNS.
func (s *service) nodeDomainChallenge() []string {
	s.domainMu.Lock()
	defer s.domainMu.Unlock()
	return append([]string(nil), s.domainChallenge...)
}

func (s *service) setNodeDomainChallenge(values []string) {
	s.domainMu.Lock()
	s.domainChallenge = values
	s.domainMu.Unlock()
}

type registrarError struct{ code string }

func (e registrarError) Error() string { return e.code }

func (s *service) registrar(op string, result any) error {
	// The registrar tests the relay's port, so it is told which one.
	body, _ := json.Marshal(map[string]any{"node_id": s.cfg.NodeID, "https_port": s.downloadHTTPSPort()})
	url := strings.TrimRight(orDefault(s.cfg.NodeDomainRegistrar, nodeDomainRegistrar), "/") + "/" + op
	ctx, cancel := context.WithTimeout(context.Background(), 2*time.Minute)
	defer cancel()
	request, err := http.NewRequestWithContext(ctx, http.MethodPost, url, bytes.NewReader(body))
	if err != nil {
		return err
	}
	request.Header.Set("Content-Type", "application/json")
	response, err := http.DefaultClient.Do(request)
	if err != nil {
		return err
	}
	defer response.Body.Close()
	data, _ := io.ReadAll(io.LimitReader(response.Body, 65536))
	var reply struct {
		Error string `json:"error"`
	}
	_ = json.Unmarshal(data, &reply)
	if reply.Error != "" {
		return registrarError{reply.Error}
	}
	if response.StatusCode != 200 {
		return fmt.Errorf("registrar %s: HTTP %d", op, response.StatusCode)
	}
	if result != nil {
		return json.Unmarshal(data, result)
	}
	return nil
}

// Runs for the life of the service, never under s.mu.
func (s *service) nodeDomainWorker() {
	if !s.nodeDomainEnabled() {
		return
	}
	reported := ""
	unreachable := 0
	for {
		wait, status := s.nodeDomainRound(&unreachable)
		if status != reported {
			log.Printf("node domain: %s", status)
			reported = status
		}
		time.Sleep(wait)
	}
}

// unreachable counts consecutive rounds in which the registrar could not reach
// this node's HTTPS download port from the internet.
func (s *service) nodeDomainRound(unreachable *int) (time.Duration, string) {
	var registered struct {
		Name    string `json:"name"`
		Address string `json:"address"`
		HTTPS   bool   `json:"https"`
	}
	if err := s.registrar("register", &registered); err != nil {
		var refused registrarError
		switch {
		case errors.As(err, &refused) && refused.code == "lifedrive.domain.not_public":
			return nodeDomainNotPublic, "not reachable from the internet; no name"
		case errors.As(err, &refused) && refused.code == "lifedrive.domain.quota":
			return nodeDomainQuotaWait, "lepan.org name quota is full"
		}
		return nodeDomainInterval, "registrar unavailable: " + err.Error()
	}
	name := nodeDomainName(s.cfg.NodeID)
	if registered.Name != name {
		return nodeDomainInterval, fmt.Sprintf("registrar answered name %q, expected %q", registered.Name, name)
	}
	// A name without a reachable download port would send visitors' downloads to a closed
	// port, with nothing to fall back to, so HTTPS is advertised only while the
	// registrar reaches it. Three misses in a row (15 minutes) withdraw it: the
	// path from AV1 drops a probe now and then.
	if !registered.HTTPS {
		*unreachable++
		if *unreachable < 3 {
			return nodeDomainInterval, name + " at " + registered.Address + "; the HTTPS download port missed a reachability check"
		}
		if err := s.writeDownloadHTTPS(""); err != nil {
			return nodeDomainInterval, "cannot withdraw HTTPS downloads: " + err.Error()
		}
		return nodeDomainInterval, name + " at " + registered.Address + fmt.Sprintf("; TCP %d is not reachable from the internet, so HTTPS downloads are not offered", s.downloadHTTPSPort())
	}
	*unreachable = 0
	if !nodeDomainCertificateValid(s.nodeDomainDir(), name) {
		if err := s.issueNodeDomainCertificate(name); err != nil {
			return nodeDomainNotPublic, "certificate not issued: " + err.Error()
		}
	}
	if err := s.writeDownloadHTTPS(name); err != nil {
		return nodeDomainInterval, "cannot advertise " + name + ": " + err.Error()
	}
	return nodeDomainInterval, name + " at " + registered.Address
}

func nodeDomainCertificateValid(dir, name string) bool {
	data, err := os.ReadFile(filepath.Join(dir, "cert.pem"))
	if err != nil {
		return false
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return false
	}
	leaf, err := x509.ParseCertificate(block.Bytes)
	return err == nil && leaf.VerifyHostname(name) == nil && time.Until(leaf.NotAfter) > nodeDomainRenewAhead
}

// Whether visitors are offered HTTPS downloads: the relay has a certificate and
// the node advertises an HTTPS origin (which node_domain.go does only while the
// registrar can reach the port from the internet).
func (s *service) httpsDownloadsOffered() bool {
	if s.relayPort.Load() == 0 {
		return false
	}
	data, err := os.ReadFile(filepath.Join(s.cfg.LeitherRoot, "lifeDrive.download-https.json"))
	if err != nil {
		return false
	}
	var advertised struct {
		Remote string `json:"remote"`
	}
	return json.Unmarshal(data, &advertised) == nil && advertised.Remote != ""
}

// lifeDrive.download-https.json is what node_ips returns as download_https; an
// empty name withdraws HTTPS downloads.
func (s *service) writeDownloadHTTPS(name string) error {
	remote := ""
	if name != "" {
		remote = "https://" + name + ":" + strconv.Itoa(s.downloadHTTPSPort())
	}
	data, _ := json.MarshalIndent(map[string]any{"remote": remote, "lan": []string{}}, "", "  ")
	path := filepath.Join(s.cfg.LeitherRoot, "lifeDrive.download-https.json")
	if current, err := os.ReadFile(path); err == nil && bytes.Equal(bytes.TrimSpace(current), data) {
		return nil
	}
	return atomicBytes(path, append(data, '\n'))
}

func pemKey(path string) (*ecdsa.PrivateKey, error) {
	data, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	block, _ := pem.Decode(data)
	if block == nil {
		return nil, errors.New("invalid key file")
	}
	return x509.ParseECPrivateKey(block.Bytes)
}

func writeKey(path string, key *ecdsa.PrivateKey) error {
	der, err := x509.MarshalECPrivateKey(key)
	if err != nil {
		return err
	}
	return atomicBytes(path, pem.EncodeToMemory(&pem.Block{Type: "EC PRIVATE KEY", Bytes: der}))
}

func (s *service) issueNodeDomainCertificate(name string) (err error) {
	dir := s.nodeDomainDir()
	if err := os.MkdirAll(dir, 0700); err != nil {
		return err
	}
	accountPath := filepath.Join(dir, "account.key")
	accountKey, keyErr := pemKey(accountPath)
	if keyErr != nil {
		if accountKey, err = ecdsa.GenerateKey(elliptic.P256(), rand.Reader); err != nil {
			return err
		}
		if err = writeKey(accountPath, accountKey); err != nil {
			return err
		}
	}
	ctx, cancel := context.WithTimeout(context.Background(), 10*time.Minute)
	defer cancel()
	client := &acme.Client{Key: accountKey, DirectoryURL: acme.LetsEncryptURL}
	if _, err = client.Register(ctx, &acme.Account{}, acme.AcceptTOS); err != nil && !errors.Is(err, acme.ErrAccountAlreadyExists) {
		return fmt.Errorf("ACME account: %w", err)
	}
	order, err := client.AuthorizeOrder(ctx, acme.DomainIDs(name))
	if err != nil {
		return fmt.Errorf("ACME order: %w", err)
	}
	var pending []*acme.Challenge
	var authzURLs, values []string
	for _, url := range order.AuthzURLs {
		authz, err := client.GetAuthorization(ctx, url)
		if err != nil {
			return err
		}
		if authz.Status == acme.StatusValid {
			continue
		}
		var dns *acme.Challenge
		for _, c := range authz.Challenges {
			if c.Type == "dns-01" {
				dns = c
			}
		}
		if dns == nil {
			return errors.New("no dns-01 challenge offered")
		}
		value, err := client.DNS01ChallengeRecord(dns.Token)
		if err != nil {
			return err
		}
		pending, authzURLs, values = append(pending, dns), append(authzURLs, url), append(values, value)
	}
	if len(values) > 0 {
		s.setNodeDomainChallenge(values)
		defer func() {
			s.setNodeDomainChallenge(nil)
			if doneErr := s.registrar("acme-done", nil); doneErr != nil {
				log.Printf("node domain: acme-done: %v", doneErr)
			}
		}()
		// The registrar reads the values back from this node over Leither and
		// answers once DNS serves them.
		if err = s.registrar("acme", nil); err != nil {
			return fmt.Errorf("registrar acme: %w", err)
		}
		for i, challenge := range pending {
			if _, err = client.Accept(ctx, challenge); err != nil {
				return err
			}
			if _, err = client.WaitAuthorization(ctx, authzURLs[i]); err != nil {
				return fmt.Errorf("ACME authorization: %w", err)
			}
		}
	}
	if order, err = client.WaitOrder(ctx, order.URI); err != nil {
		return fmt.Errorf("ACME order: %w", err)
	}
	certKey, err := ecdsa.GenerateKey(elliptic.P256(), rand.Reader)
	if err != nil {
		return err
	}
	csr, err := x509.CreateCertificateRequest(rand.Reader, &x509.CertificateRequest{Subject: pkix.Name{CommonName: name}, DNSNames: []string{name}}, certKey)
	if err != nil {
		return err
	}
	chain, _, err := client.CreateOrderCert(ctx, order.FinalizeURL, csr, true)
	if err != nil {
		return fmt.Errorf("ACME certificate: %w", err)
	}
	var certificate bytes.Buffer
	for _, der := range chain {
		_ = pem.Encode(&certificate, &pem.Block{Type: "CERTIFICATE", Bytes: der})
	}
	// The key first: the relay loads the pair when the certificate file changes.
	if err = writeKey(filepath.Join(dir, "key.pem"), certKey); err != nil {
		return err
	}
	return atomicBytes(filepath.Join(dir, "cert.pem"), certificate.Bytes())
}
