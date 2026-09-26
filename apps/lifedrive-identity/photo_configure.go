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

// Operator-only configuration. Preserve all existing and unknown fields and
// validate before the atomic write; never print the private configuration.
func configurePhotoUpload(path, address, listen, certPath, keyPath string) error {
	if path == "" || !filepath.IsAbs(certPath) || !filepath.IsAbs(keyPath) {
		return errors.New("provide -config and absolute certificate/key paths")
	}
	if address == "auto" {
		host, err := configuredPhotoHostname(path)
		if err != nil {
			return err
		}
		address = "https://" + host
	}
	origin, err := photoUploadOrigin(address, listen)
	if err != nil {
		return err
	}
	cfg := config{PhotoUploadTLSCert: certPath, PhotoUploadTLSKey: keyPath}
	if _, err := photoUploadCertificate(cfg, origin); err != nil {
		return err
	}
	raw, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	var saved map[string]json.RawMessage
	if json.Unmarshal(raw, &saved) != nil || saved == nil {
		return errors.New("invalid identity configuration")
	}
	origin.Path = ""
	for key, value := range map[string]string{
		"photo_upload_url": origin.String(), "photo_upload_listen": listen,
		"photo_upload_tls_cert": certPath, "photo_upload_tls_key": keyPath,
	} {
		saved[key], _ = json.Marshal(value)
	}
	if err := atomicJSON(path, saved); err != nil {
		return err
	}
	fmt.Println("Photo upload configuration saved. Restart only the LifeDrive identity service to load it. Leither does not need a restart.")
	return nil
}
