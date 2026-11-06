// Package transport ships a WeChat "capture bundle" from the machine that hosts
// WeChat desktop (where the SQLCipher keys are extracted) to the node that runs
// the ingester. Per the feature architecture, key capture stays on the user's
// computer and the ingester runs on the node: the computer packages the
// encrypted databases, the msg/attach media tree, and the key map, and POSTs
// them over HTTPS (TLS terminated by Cloudflare in front of the node) to the
// node's ingest endpoint, which unpacks and runs the extractor locally so the
// media bytes are already on the node for `ipfs add`.
package transport

import (
	"archive/tar"
	"compress/gzip"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"strings"
	"time"
)

// BundleVersion is the capture-bundle format version.
const BundleVersion = 1

// Meta travels in the bundle as meta.json and carries what the node needs that
// is not a file: the account owner and the image-key material.
type Meta struct {
	Version  int       `json:"version"`
	Owner    string    `json:"owner"`
	ImageAES string    `json:"image_aes,omitempty"`
	ImageXOR int       `json:"image_xor"` // -1 when unset
	Created  time.Time `json:"created"`
}

// Bundle layout inside the .tgz (fixed roots the node relies on):
//
//	meta.json
//	keys.json                      wxkey salt->key map
//	db_storage/contact/contact.db
//	db_storage/message/message_*.db
//	msg/attach/<suffix>/...        media .dat tree
const (
	pathMeta    = "meta.json"
	pathKeys    = "keys.json"
	rootDBStore = "db_storage"
	rootMsg     = "msg"
)

// WriteBundle streams a gzip-compressed tar of the capture inputs to w. It
// includes only what the extractor reads: contact.db, message_*.db, and the
// msg/attach media tree — not the whole WeChat container. When onlySuffix is
// non-empty, only that one conversation's attach subtree is bundled (the DBs are
// always included in full, so all text still extracts); this keeps a first
// end-to-end test small instead of shipping the whole media tree.
func WriteBundle(w io.Writer, dbDir, msgDir, keysPath string, meta Meta, onlySuffix string) error {
	gz := gzip.NewWriter(w)
	tw := tar.NewWriter(gz)

	metaBytes, err := json.MarshalIndent(meta, "", "  ")
	if err != nil {
		return err
	}
	if err := writeTarBytes(tw, pathMeta, metaBytes); err != nil {
		return err
	}
	if keysPath != "" {
		kb, err := os.ReadFile(keysPath)
		if err != nil {
			return fmt.Errorf("transport: read keys %q: %w", keysPath, err)
		}
		if err := writeTarBytes(tw, pathKeys, kb); err != nil {
			return err
		}
	}
	// db_storage/contact and db_storage/message only.
	for _, sub := range []string{"contact", "message"} {
		if err := addTree(tw, filepath.Join(dbDir, sub), rootDBStore+"/"+sub); err != nil {
			return err
		}
	}
	// msg/attach media tree (optionally just one conversation).
	attachRoot := filepath.Join(msgDir, "attach")
	attachPrefix := rootMsg + "/attach"
	if onlySuffix != "" {
		attachRoot = filepath.Join(attachRoot, onlySuffix)
		attachPrefix = attachPrefix + "/" + onlySuffix
	}
	if err := addTree(tw, attachRoot, attachPrefix); err != nil {
		return err
	}
	if err := tw.Close(); err != nil {
		return err
	}
	return gz.Close()
}

// ChatRoot is where an encrypted chat archive sits inside its bundle.
const ChatRoot = "chat"

// WriteDirBundle streams a gzip-compressed tar of dir (an encrypted chat
// archive with its manifest) under ChatRoot.
func WriteDirBundle(w io.Writer, dir string) error {
	gz := gzip.NewWriter(w)
	tw := tar.NewWriter(gz)
	if err := addTree(tw, dir, ChatRoot); err != nil {
		return err
	}
	if err := tw.Close(); err != nil {
		return err
	}
	return gz.Close()
}

// The manifest still names every required file. Omitted payloads are accepted
// only if the receiver independently finds the matching tag in its live catalog.
func WriteSelectedChatBundle(w io.Writer, dir string, selected []string, manifest ...[]byte) error {
	// Ciphertext does not compress. Keep the wire container compatible without
	// burning CPU attempting to deflate gigabytes of already encrypted media.
	gz, err := gzip.NewWriterLevel(w, gzip.NoCompression)
	if err != nil {
		return err
	}
	tw := tar.NewWriter(gz)
	names := selected
	if len(manifest) > 0 {
		if err := writeTarBytes(tw, ChatRoot+"/manifest.json", manifest[0]); err != nil {
			return err
		}
	} else {
		names = append([]string{"manifest.json"}, selected...)
	}
	for _, name := range names {
		if !filepath.IsLocal(name) || filepath.ToSlash(filepath.Clean(name)) != name {
			return fmt.Errorf("invalid selected file path")
		}
		path := filepath.Join(dir, filepath.FromSlash(name))
		info, err := os.Lstat(path)
		if err != nil {
			return err
		}
		if !info.Mode().IsRegular() {
			return fmt.Errorf("bundle input is not a regular file")
		}
		f, err := os.Open(path)
		if err != nil {
			return err
		}
		err = tw.WriteHeader(&tar.Header{Name: ChatRoot + "/" + name, Mode: 0600, Size: info.Size(), Typeflag: tar.TypeReg})
		if err == nil {
			_, err = io.Copy(tw, f)
		}
		f.Close()
		if err != nil {
			return err
		}
	}
	if err := tw.Close(); err != nil {
		return err
	}
	return gz.Close()
}

// addTree writes every regular file under dir into the tar under prefix,
// preserving relative structure. A missing dir is skipped (not an error): a
// capture may have no media, or a DB subdir may be laid out differently.
func addTree(tw *tar.Writer, dir, prefix string) error {
	info, err := os.Stat(dir)
	if err != nil || !info.IsDir() {
		return nil
	}
	return filepath.Walk(dir, func(p string, fi os.FileInfo, err error) error {
		if err != nil {
			return nil
		}
		if fi.IsDir() || !fi.Mode().IsRegular() {
			return nil
		}
		rel, err := filepath.Rel(dir, p)
		if err != nil {
			return nil
		}
		name := prefix + "/" + filepath.ToSlash(rel)
		f, err := os.Open(p)
		if err != nil {
			return nil
		}
		defer f.Close()
		hdr := &tar.Header{Name: name, Mode: 0o600, Size: fi.Size(), ModTime: fi.ModTime(), Typeflag: tar.TypeReg}
		if err := tw.WriteHeader(hdr); err != nil {
			return err
		}
		_, err = io.Copy(tw, f)
		return err
	})
}

func writeTarBytes(tw *tar.Writer, name string, b []byte) error {
	if err := tw.WriteHeader(&tar.Header{Name: name, Mode: 0o600, Size: int64(len(b)), ModTime: time.Now(), Typeflag: tar.TypeReg}); err != nil {
		return err
	}
	_, err := tw.Write(b)
	return err
}

// Unpacked describes where a received bundle was expanded on the node.
type Unpacked struct {
	Dir      string // temp root (caller removes it)
	DBDir    string // Dir/db_storage
	MsgDir   string // Dir/msg
	KeysPath string // Dir/keys.json ("" if none)
	Meta     Meta
}

// Unpack expands a bundle stream into a fresh temp directory under tmpRoot,
// rejecting path traversal, absolute paths, and oversized entries. The caller
// removes Unpacked.Dir when done. maxBytes caps the total uncompressed size (0
// = a 10 GiB default) to bound disk use from a hostile or runaway upload.
func Unpack(r io.Reader, tmpRoot string, maxBytes int64) (*Unpacked, error) {
	if maxBytes <= 0 {
		maxBytes = 10 << 30
	}
	dir, err := os.MkdirTemp(tmpRoot, "wci-ingest-*")
	if err != nil {
		return nil, err
	}
	gz, err := gzip.NewReader(r)
	if err != nil {
		os.RemoveAll(dir)
		return nil, fmt.Errorf("transport: gzip: %w", err)
	}
	defer gz.Close()
	tr := tar.NewReader(gz)
	var total int64
	u := &Unpacked{Dir: dir, DBDir: filepath.Join(dir, rootDBStore), MsgDir: filepath.Join(dir, rootMsg)}
	for {
		hdr, err := tr.Next()
		if err == io.EOF {
			break
		}
		if err != nil {
			os.RemoveAll(dir)
			return nil, fmt.Errorf("transport: tar: %w", err)
		}
		if hdr.Typeflag != tar.TypeReg {
			continue
		}
		dest, err := safeJoin(dir, hdr.Name)
		if err != nil {
			os.RemoveAll(dir)
			return nil, err
		}
		total += hdr.Size
		if total > maxBytes {
			os.RemoveAll(dir)
			return nil, fmt.Errorf("transport: bundle exceeds %d bytes", maxBytes)
		}
		if err := os.MkdirAll(filepath.Dir(dest), 0o700); err != nil {
			os.RemoveAll(dir)
			return nil, err
		}
		out, err := os.OpenFile(dest, os.O_CREATE|os.O_WRONLY|os.O_TRUNC, 0o600)
		if err != nil {
			os.RemoveAll(dir)
			return nil, err
		}
		if _, err := io.CopyN(out, tr, hdr.Size); err != nil {
			out.Close()
			os.RemoveAll(dir)
			return nil, err
		}
		out.Close()
	}
	if b, err := os.ReadFile(filepath.Join(dir, pathMeta)); err == nil {
		_ = json.Unmarshal(b, &u.Meta)
	}
	if _, err := os.Stat(filepath.Join(dir, pathKeys)); err == nil {
		u.KeysPath = filepath.Join(dir, pathKeys)
	}
	return u, nil
}

// safeJoin resolves name under base, rejecting absolute paths and any ".."
// escape so a crafted tar cannot write outside the temp directory.
func safeJoin(base, name string) (string, error) {
	clean := filepath.Clean("/" + filepath.ToSlash(name)) // force-rooted, collapses ..
	dest := filepath.Join(base, clean)
	if dest != base && !strings.HasPrefix(dest, base+string(os.PathSeparator)) {
		return "", fmt.Errorf("transport: unsafe path %q in bundle", name)
	}
	return dest, nil
}
