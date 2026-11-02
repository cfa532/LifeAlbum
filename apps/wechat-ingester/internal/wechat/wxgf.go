package wechat

import (
	"bytes"
	"encoding/binary"
	"errors"
	"fmt"
	"os/exec"
	"strings"
)

// wxgf is WeChat 4.x's proprietary still/animation image format. The container
// begins with the ASCII magic "wxgf"; the pixel data is HEVC (H.265) carried as
// an Annex-B NALU stream. We decode by locating the raw HEVC stream inside the
// container and handing it to ffmpeg (first frame → JPEG). This mirrors the
// approach documented in the WXAM/WXGF analysis at
// https://www.harvey.eu.org/posts/wxzm and used by chatlog's wxgf decoder.
//
// The container header layout (version, width, height, bit-packed args, and,
// for version 2, a variable list of extra headers) is only partially
// documented and varies, so decoding does NOT trust fixed header offsets.
// Instead it scans for the first HEVC start code whose NAL unit type is a
// parameter set (VPS/SPS/PPS), which is where every valid HEVC stream begins —
// a robust anchor regardless of header size or version.

var wxgfMagic = []byte("wxgf")

// IsWxgf reports whether b is a WeChat wxgf container (magic "wxgf" at offset 0).
func IsWxgf(b []byte) bool {
	return len(b) >= 4 && bytes.Equal(b[:4], wxgfMagic)
}

// WxgfInfo is the little we parse from the header, for logging and sanity only;
// decoding does not depend on it.
type WxgfInfo struct {
	HeaderLen int
	Version   int
	Width     int
	Height    int
}

// ParseWxgfHeader reads the fixed early header fields. Offsets follow the WXAM
// analysis: [0:4]="wxgf", [4]=header length, [5:7]=version, [7:9]=width (BE),
// [9:11]=height (BE). Version/width/height are best-effort and may be zero on
// variants that differ; callers treat them as advisory.
func ParseWxgfHeader(b []byte) WxgfInfo {
	var info WxgfInfo
	if len(b) >= 5 {
		info.HeaderLen = int(b[4])
	}
	if len(b) >= 11 {
		info.Version = int(binary.BigEndian.Uint16(b[5:7]))
		info.Width = int(binary.BigEndian.Uint16(b[7:9]))
		info.Height = int(binary.BigEndian.Uint16(b[9:11]))
	}
	return info
}

// hevcStream returns the Annex-B HEVC payload of a wxgf container: the slice
// from the first parameter-set start code to the end. HEVC NAL unit type is
// bits 1..6 of the byte after the start code; VPS=32, SPS=33, PPS=34 begin a
// decodable stream, so anchoring on one of those skips the proprietary header
// without parsing it and avoids matching incidental zero runs in that header.
func hevcStream(b []byte) ([]byte, error) {
	for i := 0; i+5 < len(b); i++ {
		if b[i] != 0x00 || b[i+1] != 0x00 {
			continue
		}
		var nalAt int
		switch {
		case b[i+2] == 0x01: // 3-byte start code 00 00 01
			nalAt = i + 3
		case b[i+2] == 0x00 && b[i+3] == 0x01: // 4-byte start code 00 00 00 01
			nalAt = i + 4
		default:
			continue
		}
		if nalAt >= len(b) {
			break
		}
		switch nalType := (b[nalAt] >> 1) & 0x3F; nalType {
		case 32, 33, 34: // VPS, SPS, PPS
			return b[i:], nil
		}
	}
	return nil, errors.New("wechat: no HEVC parameter-set start code in wxgf")
}

// FFmpegAvailable reports whether an ffmpeg binary can be run. bin may be "" to
// mean "ffmpeg on PATH".
func FFmpegAvailable(bin string) bool {
	if bin == "" {
		bin = "ffmpeg"
	}
	_, err := exec.LookPath(bin)
	return err == nil
}

// WxgfToImage decodes a wxgf container to a standard still image (JPEG, first
// frame) by extracting its HEVC stream and transcoding with ffmpeg. bin may be
// "" for ffmpeg on PATH. It returns the image bytes and extension ("jpg").
func WxgfToImage(b []byte, bin string) ([]byte, string, error) {
	if !IsWxgf(b) {
		return nil, "", errors.New("wechat: not a wxgf container")
	}
	stream, err := hevcStream(b)
	if err != nil {
		return nil, "", err
	}
	if bin == "" {
		bin = "ffmpeg"
	}
	// Decode the raw HEVC and emit a single JPEG frame to stdout. Reading the
	// input as -f hevc (raw Annex-B) avoids needing a container.
	out, err := runFFmpeg(bin, stream,
		"-f", "hevc", "-i", "pipe:0",
		"-frames:v", "1",
		"-f", "image2pipe", "-vcodec", "mjpeg",
		"pipe:1")
	if err != nil {
		return nil, "", fmt.Errorf("wechat: ffmpeg wxgf decode: %w", err)
	}
	if len(out) < 3 || out[0] != 0xFF || out[1] != 0xD8 || out[2] != 0xFF {
		return nil, "", errors.New("wechat: ffmpeg wxgf decode produced non-JPEG output")
	}
	return out, "jpg", nil
}

// runFFmpeg runs ffmpeg with input piped to stdin and returns captured stdout.
func runFFmpeg(bin string, input []byte, args ...string) ([]byte, error) {
	full := append([]string{"-hide_banner", "-loglevel", "error", "-nostdin"}, args...)
	cmd := exec.Command(bin, full...)
	cmd.Stdin = bytes.NewReader(input)
	var stdout, stderr bytes.Buffer
	cmd.Stdout = &stdout
	cmd.Stderr = &stderr
	if err := cmd.Run(); err != nil {
		return nil, fmt.Errorf("%v: %s", err, strings.TrimSpace(stderr.String()))
	}
	return stdout.Bytes(), nil
}
