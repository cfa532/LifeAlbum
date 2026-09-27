package main

import (
	"crypto/tls"
	"crypto/x509"
	"encoding/base32"
	"encoding/json"
	"errors"
	"fmt"
	"net"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
)

const managedPhotoDomain = "nodes.lepan.org"

// Node IDs are case-sensitive and can contain underscores. DNS labels are
// case-insensitive and cannot contain underscores, so encode the exact ID
// rather than lowercasing it and allowing distinct nodes to collide.
func managedPhotoHostname(nodeID string) (string, error) {
	if len(nodeID) != 27 {
		return "", errors.New("invalid node ID for photo hostname")
	}
	for _, c := range nodeID {
		if !strings.ContainsRune("abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789_-", c) {
			return "", errors.New("invalid node ID for photo hostname")
		}
	}
	label := base32.StdEncoding.WithPadding(base32.NoPadding).EncodeToString([]byte(nodeID))
	return strings.ToLower(label) + "." + managedPhotoDomain, nil
}

func configuredPhotoHostname(path string) (string, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return "", err
	}
	var cfg config
	if json.Unmarshal(raw, &cfg) != nil {
		return "", errors.New("invalid identity configuration")
	}
	return managedPhotoHostname(cfg.NodeID)
}

func photoUploadOrigin(address, listen string) (*url.URL, error) {
	origin, err := url.Parse(address)
	if err != nil || origin.Scheme != "https" || origin.Hostname() == "" || origin.User != nil ||
		origin.RawQuery != "" || origin.ForceQuery || origin.Fragment != "" || origin.RawFragment != "" ||
		(origin.EscapedPath() != "" && origin.EscapedPath() != "/") {
		return nil, errors.New("photo upload URL must be an HTTPS origin without a path, credentials, query or fragment")
	}
	validPort := func(value string) bool {
		port, err := strconv.Atoi(value)
		return err == nil && port > 0 && port <= 65535
	}
	if port := origin.Port(); port != "" && !validPort(port) {
		return nil, errors.New("invalid photo upload URL port")
	}
	if _, port, err := net.SplitHostPort(listen); err != nil || !validPort(port) {
		return nil, errors.New("photo upload listener needs a host:port address")
	}
	return origin, nil
}

func photoUploadCertificate(cfg config, origin *url.URL) (*tls.Certificate, error) {
	certificate, err := tls.LoadX509KeyPair(cfg.PhotoUploadTLSCert, cfg.PhotoUploadTLSKey)
	if err != nil {
		return nil, fmt.Errorf("photo upload certificate/key: %w", err)
	}
	leaf, err := x509.ParseCertificate(certificate.Certificate[0])
	if err != nil {
		return nil, err
	}
	intermediates := x509.NewCertPool()
	for _, raw := range certificate.Certificate[1:] {
		cert, err := x509.ParseCertificate(raw)
		if err != nil {
			return nil, err
		}
		intermediates.AddCert(cert)
	}
	if _, err := leaf.Verify(x509.VerifyOptions{DNSName: origin.Hostname(), Intermediates: intermediates}); err != nil {
		return nil, fmt.Errorf("photo upload needs a current, publicly trusted certificate matching its hostname: %w", err)
	}
	certificate.Leaf = leaf
	return &certificate, nil
}

func normalizedPhotoAddress(path, address, listen string) (*url.URL, error) {
	if address == "auto" {
		host, err := configuredPhotoHostname(path)
		if err != nil {
			return nil, err
		}
		address = "https://" + host
	}
	origin, err := photoUploadOrigin(address, listen)
	if err != nil {
		return nil, err
	}
	origin.Path = ""
	return origin, nil
}

func loadPhotoConfiguration(path string) (map[string]json.RawMessage, error) {
	raw, err := os.ReadFile(path)
	if err != nil {
		return nil, err
	}
	var saved map[string]json.RawMessage
	if json.Unmarshal(raw, &saved) != nil || saved == nil {
		return nil, errors.New("invalid identity configuration")
	}
	return saved, nil
}

func photoACMEHostname(origin *url.URL) (string, error) {
	if port := origin.Port(); port != "" && port != "443" {
		return "", errors.New("automatic HTTPS requires public port 443")
	}
	host := strings.ToLower(origin.Hostname())
	if len(host) > 253 || net.ParseIP(host) != nil {
		return "", errors.New("automatic HTTPS requires a DNS hostname, not an IP address")
	}
	labels := strings.Split(host, ".")
	if len(labels) < 2 {
		return "", errors.New("automatic HTTPS requires a complete DNS hostname")
	}
	for _, label := range labels {
		if len(label) == 0 || len(label) > 63 || label[0] == '-' || label[len(label)-1] == '-' {
			return "", errors.New("invalid automatic HTTPS hostname")
		}
		for _, c := range label {
			if (c < 'a' || c > 'z') && (c < '0' || c > '9') && c != '-' {
				return "", errors.New("automatic HTTPS hostname must use DNS letters, numbers and hyphens; use punycode for international names")
			}
		}
	}
	return host, nil
}

// ACME TLS-ALPN-01 validates through the same public HTTPS port used by photo
// uploads. The certificate cache is derived from state_dir and is never exposed
// through configuration, logs or the release bundle.
func configurePhotoACME(path, address, listen string, termsAccepted bool) error {
	if path == "" {
		return errors.New("provide -config")
	}
	if !termsAccepted {
		return errors.New("automatic HTTPS requires explicit -agree-acme-terms")
	}
	origin, err := normalizedPhotoAddress(path, address, listen)
	if err != nil {
		return err
	}
	host, err := photoACMEHostname(origin)
	if err != nil {
		return err
	}
	// Keep the advertised origin canonical. A router may still forward public
	// 443 to a different private listener port such as 8443.
	origin.Host = host
	saved, err := loadPhotoConfiguration(path)
	if err != nil {
		return err
	}
	for key, value := range map[string]any{
		"photo_upload_url": origin.String(), "photo_upload_listen": listen,
		"photo_upload_tls_mode": "acme", "photo_upload_acme_terms_accepted": true,
	} {
		saved[key], _ = json.Marshal(value)
	}
	delete(saved, "photo_upload_tls_cert")
	delete(saved, "photo_upload_tls_key")
	if err := atomicJSON(path, saved); err != nil {
		return err
	}
	fmt.Println("Automatic photo HTTPS configuration saved. Restart only the LifeDrive identity service to obtain the certificate. Leither does not need a restart.")
	return nil
}

// Operator-only configuration. Preserve all existing and unknown fields and
// validate before the atomic write; never print the private configuration.
func configurePhotoUpload(path, address, listen, certPath, keyPath string) error {
	if path == "" || !filepath.IsAbs(certPath) || !filepath.IsAbs(keyPath) {
		return errors.New("provide -config and absolute certificate/key paths")
	}
	origin, err := normalizedPhotoAddress(path, address, listen)
	if err != nil {
		return err
	}
	cfg := config{PhotoUploadTLSCert: certPath, PhotoUploadTLSKey: keyPath}
	if _, err := photoUploadCertificate(cfg, origin); err != nil {
		return err
	}
	saved, err := loadPhotoConfiguration(path)
	if err != nil {
		return err
	}
	for key, value := range map[string]string{
		"photo_upload_url": origin.String(), "photo_upload_listen": listen,
		"photo_upload_tls_mode": "pem", "photo_upload_tls_cert": certPath, "photo_upload_tls_key": keyPath,
	} {
		saved[key], _ = json.Marshal(value)
	}
	delete(saved, "photo_upload_acme_terms_accepted")
	if err := atomicJSON(path, saved); err != nil {
		return err
	}
	fmt.Println("Photo upload configuration saved. Restart only the LifeDrive identity service to load it. Leither does not need a restart.")
	return nil
}
