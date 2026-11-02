package wechat

import (
	"crypto/aes"
	"encoding/binary"
	"errors"
	"fmt"
)

// WeChat 4.0 image .dat format:
//   bytes 0..5  magic: 07 08 "V1"|"V2" 08 07
//   bytes 6..7  little-endian uint16 encrypt_length
//   bytes 0..14 are the 15-byte header
//   AES region  (encrypt_length/16)*16 + 16 bytes at offset 15, AES-128-ECB with
//               a FIXED per-version key, PKCS#7-padded (last byte = pad length)
//   res_data    the remainder; only its final 1 MiB is XOR'd with one byte
// The AES key is a constant (no per-user secret); the single-byte XOR key is the
// account image key — derivable from any JPEG .dat (tail XOR FF D9) or from
// `wxkey image-key`.
var datAESKeys = map[string][]byte{
	"V1": []byte("cfcd208495d565ef"),
	"V2": []byte("43e7d25eb1b9bb64"),
}

const datXorTail = 0x100000 // final 1 MiB of res_data is XOR'd

// IsDatV4 reports whether data has a WeChat 4.0 image .dat header.
func IsDatV4(data []byte) bool {
	return len(data) >= 15 && data[0] == 0x07 && data[1] == 0x08 && data[4] == 0x08 && data[5] == 0x07
}

// DeriveXorKey recovers the single-byte XOR key from a .dat whose decoded image
// ends in the JPEG EOI marker (FF D9), which is the common case.
func DeriveXorKey(data []byte) (byte, bool) {
	if len(data) < 2 {
		return 0, false
	}
	k1 := data[len(data)-1] ^ 0xD9
	k2 := data[len(data)-2] ^ 0xFF
	if k1 == k2 {
		return k1, true
	}
	return 0, false
}

// DecodeDatV4 decodes a WeChat 4.0/4.1 image .dat into image bytes plus a
// detected extension. aesKey is the 16-byte header key (per-account on 4.1.x,
// from `wxkey image-key`); if nil, the fixed 4.0.x per-version constant is used.
// xorKey is the single-byte key for the trailing region.
func DecodeDatV4(data, aesKey []byte, xorKey byte) ([]byte, string, error) {
	if !IsDatV4(data) {
		return nil, "", errors.New("wechat: not a v4 .dat")
	}
	magic := string(data[2:4])
	key := aesKey
	if len(key) == 0 {
		var ok bool
		key, ok = datAESKeys[magic]
		if !ok {
			return nil, "", fmt.Errorf("wechat: unknown .dat magic %q and no aes key given", magic)
		}
	}
	if len(key) != 16 {
		return nil, "", fmt.Errorf("wechat: aes key must be 16 bytes, got %d", len(key))
	}
	encLen := int(binary.LittleEndian.Uint16(data[6:8]))
	const start = 15
	aesLen := (encLen/16)*16 + 16
	if start+aesLen > len(data) {
		aesLen = len(data) - start
		aesLen -= aesLen % 16
	}
	if aesLen < 0 {
		aesLen = 0
	}
	block, err := aes.NewCipher(key)
	if err != nil {
		return nil, "", err
	}
	enc := data[start : start+aesLen]
	dec := make([]byte, aesLen)
	for i := 0; i+16 <= aesLen; i += 16 {
		block.Decrypt(dec[i:i+16], enc[i:i+16])
	}
	// strip PKCS#7 padding from the decrypted region
	if n := len(dec); n > 0 {
		if pad := int(dec[n-1]); pad > 0 && pad <= 16 && pad <= n {
			dec = dec[:n-pad]
		}
	}
	res := data[start+aesLen:]
	out := make([]byte, 0, len(dec)+len(res))
	out = append(out, dec...)
	xStart := 0
	if len(res) > datXorTail {
		xStart = len(res) - datXorTail
		out = append(out, res[:xStart]...)
	}
	tail := make([]byte, len(res)-xStart)
	for i := range tail {
		tail[i] = res[xStart+i] ^ xorKey
	}
	out = append(out, tail...)
	return out, imageExt(out), nil
}

func imageExt(b []byte) string {
	switch {
	case len(b) >= 3 && b[0] == 0xFF && b[1] == 0xD8 && b[2] == 0xFF:
		return "jpg"
	case len(b) >= 8 && b[0] == 0x89 && b[1] == 'P' && b[2] == 'N' && b[3] == 'G':
		return "png"
	case len(b) >= 6 && b[0] == 'G' && b[1] == 'I' && b[2] == 'F':
		return "gif"
	case len(b) >= 2 && b[0] == 'B' && b[1] == 'M':
		return "bmp"
	case len(b) >= 12 && b[0] == 'R' && b[1] == 'I' && b[2] == 'F' && b[3] == 'F':
		return "webp"
	default:
		return "bin"
	}
}
