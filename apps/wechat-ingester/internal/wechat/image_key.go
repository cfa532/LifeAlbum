package wechat

import (
	"encoding/hex"
	"encoding/json"
	"errors"
	"os"
)

// The separate image key is optional for preservation of original .dat files.
// A supplied key is read from an owner-only file, never CLI key arguments.
func LoadImageKey(path string) (ImageKey, error) {
	info, err := os.Stat(path)
	if err != nil {
		return ImageKey{}, err
	}
	if !info.Mode().IsRegular() || info.Mode().Perm()&0077 != 0 {
		return ImageKey{}, errors.New("image-key file must be a regular, owner-only file (mode 600)")
	}
	b, err := os.ReadFile(path)
	if err != nil {
		return ImageKey{}, err
	}
	var value struct {
		Key string `json:"key"`
		XOR *int   `json:"xor_key"`
	}
	if json.Unmarshal(b, &value) != nil {
		return ImageKey{}, errors.New("invalid image-key JSON")
	}
	k := []byte(value.Key)
	if len(k) == 32 {
		if decoded, e := hex.DecodeString(value.Key); e == nil {
			k = decoded
		}
	}
	if len(k) != 16 || value.XOR == nil || *value.XOR < 0 || *value.XOR > 255 {
		return ImageKey{}, errors.New("image-key file needs a 16-byte key and xor_key between 0 and 255")
	}
	return ImageKey{AES: k, XOR: byte(*value.XOR)}, nil
}
