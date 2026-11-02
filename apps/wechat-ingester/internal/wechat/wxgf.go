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
// Instead it scans for HEVC start codes whose NAL unit type is a parameter set
// (VPS/SPS/PPS), which is where every valid HEVC stream begins — a robust
// anchor regardless of header size or version — and skips a monochrome alpha
// stream in favour of the colour one (see hevcStream).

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
// from the first parameter-set start code of the colour stream to the end.
// HEVC NAL unit type is bits 1..6 of the byte after the start code; VPS=32,
// SPS=33, PPS=34 begin a decodable stream, so anchoring on one of those skips
// the proprietary header without parsing it and avoids matching incidental zero
// runs in that header.
//
// An image with transparency carries two streams, each opened by its own VPS:
// a monochrome alpha mask and the colour picture. The mask can come first (a
// fully opaque image's mask decodes to solid white), so the stream whose SPS
// says chroma_format_idc != 0 is chosen; a single stream is used as is.
func hevcStream(b []byte) ([]byte, error) {
	nals := hevcNALs(b)
	first := -1
	var vps []int
	for k, n := range nals {
		switch n.typ {
		case 32, 33, 34: // VPS, SPS, PPS
			if first < 0 {
				first = k
			}
		}
		if n.typ == 32 {
			vps = append(vps, k)
		}
	}
	if first < 0 {
		return nil, errors.New("wechat: no HEVC parameter-set start code in wxgf")
	}
	if len(vps) > 1 {
		for v, k := range vps {
			end := len(nals)
			if v+1 < len(vps) {
				end = vps[v+1]
			}
			for _, n := range nals[k:end] {
				if n.typ == 33 && spsHasChroma(b[n.payload:n.end]) {
					return b[nals[k].start:], nil
				}
			}
		}
	}
	return b[nals[first].start:], nil
}

// hevcNAL locates one NAL unit: start is its start code, payload the byte after
// the start code (the NAL header), end the next start code or len(b).
type hevcNAL struct {
	typ                 byte
	start, payload, end int
}

// hevcNALs lists the NAL units after each 3- or 4-byte Annex-B start code.
func hevcNALs(b []byte) []hevcNAL {
	var nals []hevcNAL
	for i := 0; i+3 < len(b); i++ {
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
		if len(nals) > 0 {
			nals[len(nals)-1].end = i
		}
		nals = append(nals, hevcNAL{typ: (b[nalAt] >> 1) & 0x3F, start: i, payload: nalAt, end: len(b)})
		i = nalAt
	}
	return nals
}

// spsHasChroma reports whether an SPS NAL unit (header included) declares
// chroma_format_idc != 0, i.e. a colour rather than monochrome stream.
func spsHasChroma(nal []byte) bool {
	// Drop emulation-prevention bytes (00 00 03) to get the RBSP.
	rbsp := make([]byte, 0, len(nal))
	zeros := 0
	for _, c := range nal {
		if zeros >= 2 && c == 0x03 {
			zeros = 0
			continue
		}
		if c == 0 {
			zeros++
		} else {
			zeros = 0
		}
		rbsp = append(rbsp, c)
	}
	r := bitReader{b: rbsp, pos: 16} // skip the 2-byte NAL header
	r.skip(4)                        // sps_video_parameter_set_id
	maxSubLayersMinus1 := int(r.bits(3))
	r.skip(1)  // sps_temporal_id_nesting_flag
	r.skip(96) // general profile_tier_level and general_level_idc
	var profilePresent, levelPresent []bool
	for i := 0; i < maxSubLayersMinus1; i++ {
		profilePresent = append(profilePresent, r.bits(1) == 1)
		levelPresent = append(levelPresent, r.bits(1) == 1)
	}
	if maxSubLayersMinus1 > 0 {
		r.skip(2 * (8 - maxSubLayersMinus1)) // reserved_zero_2bits
	}
	for i := 0; i < maxSubLayersMinus1; i++ {
		if profilePresent[i] {
			r.skip(88)
		}
		if levelPresent[i] {
			r.skip(8)
		}
	}
	r.ue() // sps_seq_parameter_set_id
	return !r.overrun && r.ue() != 0
}

// bitReader reads big-endian bits and unsigned Exp-Golomb codes from an RBSP.
type bitReader struct {
	b       []byte
	pos     int
	overrun bool
}

func (r *bitReader) skip(n int) { r.pos += n }

func (r *bitReader) bits(n int) uint32 {
	var v uint32
	for ; n > 0; n-- {
		if r.pos>>3 >= len(r.b) {
			r.overrun = true
			return 0
		}
		v = v<<1 | uint32(r.b[r.pos>>3]>>(7-uint(r.pos&7))&1)
		r.pos++
	}
	return v
}

func (r *bitReader) ue() uint32 {
	zeros := 0
	for r.bits(1) == 0 && !r.overrun {
		if zeros++; zeros > 31 {
			r.overrun = true
			return 0
		}
	}
	return (1<<uint(zeros) - 1) + r.bits(zeros)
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
		"-f", "image2pipe", "-vcodec", "mjpeg", "-q:v", "2", // near-lossless; the default visibly degrades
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
