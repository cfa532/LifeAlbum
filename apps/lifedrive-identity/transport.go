package main

import (
	"bytes"
	"crypto/aes"
	"crypto/cipher"
	"crypto/ecdh"
	"crypto/hmac"
	"crypto/rand"
	"crypto/sha256"
	"encoding/base64"
	"encoding/json"
	"errors"
	"io"
	"net/http"
	"os"
	"path/filepath"
)

// The setup invitation pins this node's transport public key. Addresses remain
// discoverable and replaceable; neither TLS certificates nor DNS names identify
// the household. Request and response use different keys, bound to this node
// and the client's fresh ephemeral key. The inner device proof still authorizes
// each operation and durably rejects replay.
func (s *service) transportKey() error {
	path := filepath.Join(s.cfg.StateDir, "transport.key")
	raw, err := os.ReadFile(path)
	if os.IsNotExist(err) {
		if len(s.state.Users) > 0 && s.cfg.Transport == "leither" {
			return errors.New("node transport key missing; restore it from the node backup")
		}
		key, e := ecdh.X25519().GenerateKey(rand.Reader)
		if e != nil {
			return e
		}
		raw = key.Bytes()
		f, e := os.OpenFile(path, os.O_CREATE|os.O_EXCL|os.O_WRONLY, 0600)
		if e != nil {
			return e
		}
		_, e = f.Write(raw)
		if e == nil {
			e = f.Sync()
		}
		closeErr := f.Close()
		if e != nil {
			return e
		}
		if closeErr != nil {
			return closeErr
		}
	} else if err != nil {
		return err
	}
	s.tunnelKey, err = ecdh.X25519().NewPrivateKey(raw)
	return err
}
func tunnelAEAD(shared, client, server []byte, node, direction string) (cipher.AEAD, error) {
	salt := append(append([]byte{}, client...), server...)
	extract := hmac.New(sha256.New, salt)
	extract.Write(shared)
	expand := hmac.New(sha256.New, extract.Sum(nil))
	expand.Write([]byte("lifedrive-transport/v1:" + node + ":" + direction))
	expand.Write([]byte{1})
	block, err := aes.NewCipher(expand.Sum(nil))
	if err != nil {
		return nil, err
	}
	return cipher.NewGCM(block)
}

// plainChunkKey carries an upload chunk that the MApp delivered as a binary
// argument beside the sealed packet. It is not encrypted: the signed body names
// its SHA-256 (see handle), which keeps it tamper-proof without base64 inside
// the packet, where a 4 MiB chunk became a 7.5 MB request.
type plainChunkKey struct{}

func (s *service) sealed(w http.ResponseWriter, r *http.Request) {
	if r.Method != "POST" {
		w.WriteHeader(405)
		return
	}
	raw, err := io.ReadAll(http.MaxBytesReader(w, r.Body, 9*1024*1024))
	if err != nil {
		failure(w, errors.New("request too large"))
		return
	}
	var packet struct {
		Key   string `json:"key"`
		Nonce string `json:"nonce"`
		Data  string `json:"data"`
	}
	if json.Unmarshal(raw, &packet) != nil {
		w.WriteHeader(400)
		return
	}
	decode := base64.RawURLEncoding.DecodeString
	pub, e := decode(packet.Key)
	if e != nil {
		w.WriteHeader(400)
		return
	}
	client, e := ecdh.X25519().NewPublicKey(pub)
	if e != nil {
		w.WriteHeader(400)
		return
	}
	shared, e := s.tunnelKey.ECDH(client)
	if e != nil {
		w.WriteHeader(400)
		return
	}
	server := s.tunnelKey.PublicKey().Bytes()
	aead, e := tunnelAEAD(shared, pub, server, s.cfg.NodeID, "request")
	if e != nil {
		w.WriteHeader(400)
		return
	}
	nonce, e := decode(packet.Nonce)
	if e != nil || len(nonce) != aead.NonceSize() {
		w.WriteHeader(400)
		return
	}
	encrypted, e := decode(packet.Data)
	if e != nil {
		w.WriteHeader(400)
		return
	}
	plain, e := aead.Open(nil, nonce, encrypted, []byte(s.cfg.NodeID))
	if e != nil {
		w.WriteHeader(400)
		return
	}
	var proof struct {
		Body      string `json:"body"`
		Key       string `json:"device_key"`
		Signature string `json:"signature"`
	}
	if json.Unmarshal(plain, &proof) != nil {
		w.WriteHeader(400)
		return
	}
	request, _ := http.NewRequest("POST", "http://localhost/v1/request", bytes.NewBufferString(proof.Body))
	request = request.WithContext(r.Context())
	request.Header.Set("X-LifeDrive-Key", proof.Key)
	request.Header.Set("X-LifeDrive-Signature", proof.Signature)
	result := &transportResponse{header: make(http.Header)}
	s.handle(result, request)
	aead, e = tunnelAEAD(shared, pub, server, s.cfg.NodeID, "response")
	if e != nil {
		w.WriteHeader(500)
		return
	}
	nonce = make([]byte, aead.NonceSize())
	if _, e = rand.Read(nonce); e != nil {
		w.WriteHeader(500)
		return
	}
	encode := base64.RawURLEncoding.EncodeToString
	reply(w, 200, map[string]any{"success": true, "data": map[string]string{"nonce": encode(nonce), "data": encode(aead.Seal(nil, nonce, result.Body.Bytes(), []byte(s.cfg.NodeID)))}})
}

type transportResponse struct {
	header http.Header
	Body   bytes.Buffer
}

func (r *transportResponse) Header() http.Header { return r.header }
func (r *transportResponse) WriteHeader(_ int)   {}
func (r *transportResponse) Write(data []byte) (int, error) {
	if r.Body.Len()+len(data) > 8*1024*1024 {
		return 0, errors.New("household response too large")
	}
	return r.Body.Write(data)
}
