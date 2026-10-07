package main

import (
	"bytes"
	"encoding/binary"
	"image"
	"image/jpeg"
)

// exifInfo reads a JPEG's first bytes: the orientation (tag 0x0112 of the first
// directory, 1 when absent) and the small preview JPEG a camera embeds in the
// second directory (tags 0x0201 offset and 0x0202 length), nil when there is none.
func exifInfo(prefix []byte) (orientation int, thumbnail []byte) {
	orientation = 1
	if len(prefix) < 4 || prefix[0] != 0xFF || prefix[1] != 0xD8 {
		return
	}
	for i := 2; i+4 <= len(prefix) && prefix[i] == 0xFF; {
		marker, length := prefix[i+1], int(prefix[i+2])<<8|int(prefix[i+3])
		if marker == 0xDA || length < 2 || i+2+length > len(prefix) {
			return
		}
		if segment := prefix[i+4 : i+2+length]; marker == 0xE1 && len(segment) >= 14 && string(segment[:6]) == "Exif\x00\x00" {
			tiff := segment[6:]
			var order binary.ByteOrder = binary.LittleEndian
			if string(tiff[:2]) == "MM" {
				order = binary.BigEndian
			} else if string(tiff[:2]) != "II" {
				return
			}
			ifd := int(order.Uint32(tiff[4:8]))
			if ifd < 8 || ifd+2 > len(tiff) {
				return
			}
			count := int(order.Uint16(tiff[ifd : ifd+2]))
			for n, entry := 0, ifd+2; n < count && entry+12 <= len(tiff); n, entry = n+1, entry+12 {
				if order.Uint16(tiff[entry:entry+2]) == 0x0112 {
					if value := int(order.Uint16(tiff[entry+8 : entry+10])); value >= 1 && value <= 8 {
						orientation = value
					}
				}
			}
			next := ifd + 2 + 12*count
			if next+4 > len(tiff) {
				return
			}
			second := int(order.Uint32(tiff[next : next+4]))
			if second < 8 || second+2 > len(tiff) {
				return
			}
			var offset, size int
			for n, entry := 0, second+2; n < int(order.Uint16(tiff[second:second+2])) && entry+12 <= len(tiff); n, entry = n+1, entry+12 {
				switch order.Uint16(tiff[entry : entry+2]) {
				case 0x0201:
					offset = int(order.Uint32(tiff[entry+8 : entry+12]))
				case 0x0202:
					size = int(order.Uint32(tiff[entry+8 : entry+12]))
				}
			}
			if offset > 0 && size > 0 && offset+size <= len(tiff) {
				thumbnail = tiff[offset : offset+size]
			}
			return
		}
		i += 2 + length
	}
	return
}

// embeddedThumbnail turns a camera's own preview upright and re-encodes it, when it is
// already small enough to serve. Larger previews are left to the full decoder.
func embeddedThumbnail(thumbnail []byte, orientation int) ([]byte, bool) {
	if len(thumbnail) < 4 {
		return nil, false
	}
	source, err := jpeg.Decode(bytes.NewReader(thumbnail))
	if err != nil {
		return nil, false
	}
	bounds := source.Bounds()
	if bounds.Dx() == 0 || bounds.Dy() == 0 || bounds.Dx() > 320 || bounds.Dy() > 320 {
		return nil, false
	}
	return uprightJPEG(source, orientation)
}

// uprightJPEG turns pixels upright for an EXIF orientation and encodes the JPEG a phone receives.
func uprightJPEG(source image.Image, orientation int) ([]byte, bool) {
	bounds := source.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	dw, dh := w, h
	if orientation >= 5 && orientation <= 8 {
		dw, dh = h, w
	}
	target := image.NewRGBA(image.Rect(0, 0, dw, dh))
	for y := 0; y < dh; y++ {
		for x := 0; x < dw; x++ {
			sx, sy := x, y
			switch orientation {
			case 2:
				sx = w - 1 - x
			case 3:
				sx, sy = w-1-x, h-1-y
			case 4:
				sy = h - 1 - y
			case 5:
				sx, sy = y, x
			case 6:
				sx, sy = y, h-1-x
			case 7:
				sx, sy = w-1-y, h-1-x
			case 8:
				sx, sy = w-1-y, x
			}
			target.Set(x, y, source.At(bounds.Min.X+sx, bounds.Min.Y+sy))
		}
	}
	var out bytes.Buffer
	if jpeg.Encode(&out, target, &jpeg.Options{Quality: 80}) != nil || !validPoster(out.Bytes()) {
		return nil, false
	}
	return out.Bytes(), true
}
