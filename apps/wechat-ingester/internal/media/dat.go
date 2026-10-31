// Package media decodes WeChat's on-disk media and resolves message media
// references to files.
package media

import (
	"errors"
	"fmt"
)

// ErrKeyedDat marks a .dat whose format needs the keyed (AES) decode path,
// which depends on the account key and is wired alongside the DB layer.
var ErrKeyedDat = errors.New("media: .dat uses keyed (V1/V2) format; needs account key path")

// imageSignatures maps a known decoded header to its file extension. WeChat's
// legacy image .dat obfuscation XORs every byte with a single constant, so we
// can recover that constant from the first byte of a known signature.
var imageSignatures = []struct {
	magic []byte
	ext   string
}{
	{[]byte{0xFF, 0xD8, 0xFF}, "jpg"},
	{[]byte{0x89, 0x50, 0x4E, 0x47}, "png"},
	{[]byte{0x47, 0x49, 0x46, 0x38}, "gif"},
	{[]byte{0x42, 0x4D}, "bmp"},
	{[]byte{0x49, 0x49, 0x2A, 0x00}, "tiff"},
	{[]byte{0x52, 0x49, 0x46, 0x46}, "webp"}, // RIFF....WEBP
}

// DecodeDat attempts to turn a WeChat image .dat back into real image bytes.
//
// It handles the legacy single-byte-XOR obfuscation used by many 3.x images by
// inferring the XOR key from a known image signature. Files in the newer V1/V2
// container format (identified by their header) are reported with ErrKeyedDat
// so the caller can route them through the keyed decode path once that is
// wired; it does not guess and produce corrupt output.
//
// Returns the decoded bytes and the detected file extension.
func DecodeDat(raw []byte) ([]byte, string, error) {
	if len(raw) < 4 {
		return nil, "", fmt.Errorf("media: .dat too short (%d bytes)", len(raw))
	}

	// Newer container format: WeChat 4.x writes a small magic header
	// (observed e.g. 0x07 0x08 ... with a "V2" marker). These are not a simple
	// XOR and need the keyed path.
	if raw[0] == 0x07 && (raw[1] == 0x08 || raw[1] == 0x09) {
		return nil, "", ErrKeyedDat
	}

	// Legacy single-byte XOR: find a key that turns raw[0] into a known magic.
	for _, sig := range imageSignatures {
		key := raw[0] ^ sig.magic[0]
		if matchesXOR(raw, sig.magic, key) {
			out := make([]byte, len(raw))
			for i, b := range raw {
				out[i] = b ^ key
			}
			return out, sig.ext, nil
		}
	}
	return nil, "", fmt.Errorf("media: unrecognized .dat format (first bytes %x)", raw[:4])
}

func matchesXOR(raw, magic []byte, key byte) bool {
	if len(raw) < len(magic) {
		return false
	}
	for i := range magic {
		if raw[i]^key != magic[i] {
			return false
		}
	}
	return true
}
