package main

// A RAW photo's thumbnail is the camera's own rendered JPEG preview, found in the
// file's container and scaled like any photo. Sensor data is never decoded and
// FFmpeg is not used. Read are only the container's first bytes and the chosen
// preview, so a 40 MB original costs well under a megabyte on most cameras.
// Formats: TIFF-based RAW (DNG, ARW, NEF, CR2, RW2, PEF, SRW, …), Fuji RAF and
// Canon CR3. A file without a usable preview answers "unavailable", and the
// client keeps its own decoder for it.

import (
	"bytes"
	"encoding/binary"
	"errors"
	"image/jpeg"
	"sort"
	"time"
)

const (
	// Containers keep their directories near the start; previews may lie beyond.
	rawPrefixBytes = 1024 * 1024
	// Larger embedded JPEGs are full-size renderings, not previews worth reading.
	rawPreviewMaxBytes = 16 * 1024 * 1024
	rawMaxDirectories  = 32
)

type rawPreview struct{ offset, length int64 }

// rawReader serves the container from one read of the file's first bytes and reads
// past them only for a preview stored further in.
type rawReader struct {
	p        *posterCache
	job      posterJob
	prefix   []byte
	read     int64
	deadline time.Time
}

func (r *rawReader) at(off, n int64) ([]byte, error) {
	if off < 0 || n < 0 || off+n > r.job.size {
		return nil, errors.New("raw read out of range")
	}
	if off+n <= int64(len(r.prefix)) {
		return r.prefix[off : off+n], nil
	}
	data := make([]byte, 0, n)
	for int64(len(data)) < n {
		if time.Now().After(r.deadline) {
			return nil, errors.New("photo read timed out")
		}
		part, err := r.p.readJob(r.job, off+int64(len(data)), min(r.job.chunk(), n-int64(len(data))))
		if err != nil || len(part) == 0 {
			return nil, errors.New("photo read failed")
		}
		data = append(data, part...)
		r.read += int64(len(part))
	}
	return data, nil
}

// rawThumbnail tries the embedded JPEGs from smallest to largest and uses the first
// that fills a thumbnail; a smaller one is kept only when nothing larger decodes.
func (p *posterCache) rawThumbnail(job posterJob) ([]byte, int64, error) {
	r := &rawReader{p: p, job: job, deadline: time.Now().Add(30 * time.Second)}
	prefix, err := r.at(0, min(job.size, rawPrefixBytes))
	if err != nil {
		return nil, r.read, err
	}
	r.prefix = prefix
	previews, orientation := rawPreviews(r.at, prefix, job.size)
	sort.Slice(previews, func(i, j int) bool { return previews[i].length < previews[j].length })
	var small []byte
	for i, c := range previews {
		if c.length < 4 || c.length > rawPreviewMaxBytes || c.offset+c.length > job.size {
			continue
		}
		data, err := r.at(c.offset, c.length)
		if err != nil {
			return nil, r.read, err
		}
		shape, err := jpeg.DecodeConfig(bytes.NewReader(data))
		if data[0] != 0xFF || data[1] != 0xD8 || err != nil || shape.Width <= 0 || shape.Height <= 0 || shape.Width*shape.Height > goThumbnailMaxPixels {
			continue
		}
		if max(shape.Width, shape.Height) < 320 && i < len(previews)-1 {
			small = data
			continue
		}
		if out, ok := rawJPEG(data, orientation); ok {
			return out, r.read, nil
		}
	}
	if small != nil {
		if out, ok := rawJPEG(small, orientation); ok {
			return out, r.read, nil
		}
	}
	return nil, r.read, errors.New("no usable RAW preview")
}

func rawJPEG(data []byte, orientation int) ([]byte, bool) {
	source, err := jpeg.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, false
	}
	return uprightJPEG(shrink(source, 320), orientation)
}

// rawPreviews lists a container's embedded JPEGs and the orientation they are shown in.
func rawPreviews(at func(off, n int64) ([]byte, error), prefix []byte, size int64) ([]rawPreview, int) {
	switch {
	case len(prefix) >= 92 && string(prefix[:15]) == "FUJIFILMCCD-RAW":
		// The RAF header names one JPEG, which carries its own EXIF orientation.
		c := rawPreview{int64(binary.BigEndian.Uint32(prefix[84:88])), int64(binary.BigEndian.Uint32(prefix[88:92]))}
		orientation := 1
		if head, err := at(c.offset, min(c.length, 65536)); err == nil {
			orientation, _ = exifInfo(head)
		}
		return []rawPreview{c}, orientation
	case len(prefix) >= 12 && string(prefix[4:12]) == "ftypcrx ":
		return cr3Previews(at, size)
	case len(prefix) >= 8 && (string(prefix[:2]) == "II" || string(prefix[:2]) == "MM"):
		return tiffPreviews(at, 0, size)
	}
	return nil, 1
}

// tiffPreviews walks IFD0, its chain and SubIFDs of a TIFF-based RAW whose header
// starts at base. The header's magic number varies by vendor (ORF, RW2), so only the
// byte order and first directory offset are read. Offsets are relative to base.
func tiffPreviews(at func(off, n int64) ([]byte, error), base, size int64) ([]rawPreview, int) {
	head, err := at(base, 8)
	if err != nil {
		return nil, 1
	}
	var order binary.ByteOrder = binary.LittleEndian
	if string(head[:2]) == "MM" {
		order = binary.BigEndian
	}
	var previews []rawPreview
	orientation := 1
	seen := map[int64]bool{}
	pending := []int64{int64(order.Uint32(head[4:8]))}
	for first := true; len(pending) > 0 && len(seen) < rawMaxDirectories; first = false {
		ifd := pending[0]
		pending = pending[1:]
		if ifd < 8 || seen[ifd] || base+ifd+2 > size {
			continue
		}
		seen[ifd] = true
		countBytes, err := at(base+ifd, 2)
		if err != nil {
			continue
		}
		count := int64(order.Uint16(countBytes))
		entries, err := at(base+ifd+2, min(count*12+4, size-base-ifd-2))
		if err != nil || int64(len(entries)) < count*12 {
			continue
		}
		var compression, photometric, stripOffset, stripLength, jpegOffset, jpegLength, panasonicOffset, panasonicLength int64
		for i := int64(0); i < count; i++ {
			e := entries[i*12 : i*12+12]
			tag, kind, n := order.Uint16(e[0:2]), order.Uint16(e[2:4]), int64(order.Uint32(e[4:8]))
			value := int64(order.Uint32(e[8:12]))
			if kind == 3 {
				value = int64(order.Uint16(e[8:10]))
			}
			switch tag {
			case 0x0112:
				if first && value >= 1 && value <= 8 {
					orientation = int(value)
				}
			case 0x0103:
				compression = value
			case 0x0106:
				photometric = value
			case 0x0111:
				if n == 1 {
					stripOffset = value
				}
			case 0x0117:
				if n == 1 {
					stripLength = value
				}
			case 0x0201:
				jpegOffset = value
			case 0x0202:
				jpegLength = value
			case 0x002E:
				// Panasonic RW2 keeps its preview JPEG as an undefined-type value in IFD0.
				if kind == 7 && n > 4 {
					panasonicOffset, panasonicLength = value, n
				}
			case 0x014A:
				if n == 1 {
					pending = append(pending, value)
				} else if n > 1 && n <= rawMaxDirectories && (kind == 4 || kind == 13) {
					if list, err := at(base+value, n*4); err == nil {
						for j := int64(0); j < n; j++ {
							pending = append(pending, int64(order.Uint32(list[j*4:j*4+4])))
						}
					}
				}
			}
		}
		if jpegOffset > 0 && jpegLength > 0 {
			previews = append(previews, rawPreview{base + jpegOffset, jpegLength})
		}
		if panasonicOffset > 0 {
			previews = append(previews, rawPreview{base + panasonicOffset, panasonicLength})
		}
		// A JPEG-compressed strip that is not sensor data (CFA or linear raw) is a rendered preview.
		if (compression == 6 || compression == 7) && photometric != 32803 && photometric != 34892 && stripOffset > 0 && stripLength > 0 {
			previews = append(previews, rawPreview{base + stripOffset, stripLength})
		}
		if next := entries[count*12:]; len(next) >= 4 {
			pending = append(pending, int64(order.Uint32(next[:4])))
		}
	}
	return previews, orientation
}

var (
	cr3MetadataUUID = []byte{0x85, 0xc0, 0xb6, 0x87, 0x82, 0x0f, 0x11, 0xe0, 0x81, 0x11, 0xf4, 0xce, 0x46, 0x2b, 0x6a, 0x48}
	cr3PreviewUUID  = []byte{0xea, 0xf4, 0x2b, 0x5e, 0x1c, 0x98, 0x4b, 0x88, 0xb9, 0xfb, 0xb7, 0xdc, 0x40, 0x6e, 0x4d, 0x16}
)

// cr3Previews reads a Canon CR3 (ISO base media) file's top-level boxes: the preview
// box holds a JPEG of about 1620 pixels, and moov's Canon box holds a 160-pixel
// thumbnail (THMB) and the TIFF directory with the orientation (CMT1).
func cr3Previews(at func(off, n int64) ([]byte, error), size int64) ([]rawPreview, int) {
	var previews []rawPreview
	orientation := 1
	for off, boxes := int64(0), 0; off+16 <= size && boxes < 64; boxes++ {
		head, err := at(off, 16)
		if err != nil {
			break
		}
		length, kind, header := int64(binary.BigEndian.Uint32(head[:4])), string(head[4:8]), int64(8)
		if length == 1 {
			length, header = int64(binary.BigEndian.Uint64(head[8:16])), 16
		} else if length == 0 {
			length = size - off
		}
		if length < header || off+length > size {
			break
		}
		switch kind {
		case "moov":
			if length <= 8*1024*1024 {
				if moov, err := at(off+header, length-header); err == nil {
					cr3Metadata(moov, off+header, &previews, &orientation)
				}
			}
		case "uuid":
			if length >= header+16+8 {
				if id, err := at(off+header, 16); err == nil && bytes.Equal(id, cr3PreviewUUID) {
					start := off + header + 16
					if probe, err := at(start, min(length-header-16, 256)); err == nil {
						if i := bytes.Index(probe, []byte{0xFF, 0xD8, 0xFF}); i >= 0 {
							previews = append(previews, rawPreview{start + int64(i), length - header - 16 - int64(i)})
						}
					}
				}
			}
		}
		off += length
	}
	return previews, orientation
}

func cr3Metadata(moov []byte, base int64, previews *[]rawPreview, orientation *int) {
	isoBoxes(moov, func(kind string, payload []byte, at int64) {
		if kind != "uuid" || len(payload) < 16 || !bytes.Equal(payload[:16], cr3MetadataUUID) {
			return
		}
		isoBoxes(payload[16:], func(kind string, child []byte, childAt int64) {
			switch kind {
			case "CMT1":
				_, *orientation = tiffPreviews(func(off, n int64) ([]byte, error) {
					if off < 0 || n < 0 || off+n > int64(len(child)) {
						return nil, errors.New("out of range")
					}
					return child[off : off+n], nil
				}, 0, int64(len(child)))
			case "THMB":
				if i := bytes.Index(child, []byte{0xFF, 0xD8, 0xFF}); i >= 0 {
					*previews = append(*previews, rawPreview{base + at + 16 + childAt + int64(i), int64(len(child) - i)})
				}
			}
		})
	})
}

// isoBoxes calls fn with each box's type, payload and payload offset within data.
func isoBoxes(data []byte, fn func(kind string, payload []byte, at int64)) {
	for off := 0; off+8 <= len(data); {
		length, header := int(binary.BigEndian.Uint32(data[off:off+4])), 8
		if length == 1 && off+16 <= len(data) {
			length, header = int(binary.BigEndian.Uint64(data[off+8:off+16])), 16
		} else if length == 0 {
			length = len(data) - off
		}
		if length < header || off+length > len(data) {
			return
		}
		fn(string(data[off+4:off+8]), data[off+header:off+length], int64(off+header))
		off += length
	}
}
