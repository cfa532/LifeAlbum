package main

// FFmpeg is not an installed requirement of the node, so photos have a built-in
// decoder: JPEG, PNG and GIF through the standard library, and RAW through its
// embedded JPEG preview. It is used when FFmpeg is absent or fails on a photo. Videos, WebP, TIFF and HEIC still need FFmpeg; without
// it the node answers "unavailable" and the file keeps its icon.

import (
	"bytes"
	"errors"
	"fmt"
	"image"
	_ "image/gif"
	_ "image/png"
	"time"
)

const (
	// The whole file is held in memory, and a decoded frame is several bytes per pixel.
	goThumbnailMaxBytes  = 64 * 1024 * 1024
	goThumbnailMaxPixels = 50_000_000
)

// goDecodable names the photo formats this service can decode without FFmpeg.
func goDecodable(format string) bool {
	return format == "jpeg_pipe" || format == "png_pipe" || format == "gif" || format == "raw"
}

// canMake reports whether this node can make a thumbnail for a format at all.
func (p *posterCache) canMake(format string, image bool) bool {
	if format == "heif" {
		return p.ffmpeg != "" && p.ffprobe != ""
	}
	return p.ffmpeg != "" || (image && goDecodable(format))
}

// goThumbnail reads a photo whole, scales it to fit 320 pixels and turns it upright.
func (p *posterCache) goThumbnail(job posterJob, orientation int) ([]byte, int64, error) {
	if job.size <= 0 || job.size > goThumbnailMaxBytes {
		return nil, 0, errors.New("photo too large for the built-in decoder")
	}
	data, err := job.readAll(time.Now().Add(coverJobLimit))
	read := int64(len(data))
	if err != nil {
		return nil, read, err
	}
	shape, _, err := image.DecodeConfig(bytes.NewReader(data))
	if err != nil || shape.Width <= 0 || shape.Height <= 0 || shape.Width*shape.Height > goThumbnailMaxPixels {
		return nil, read, errors.New("photo cannot be decoded here")
	}
	source, _, err := image.Decode(bytes.NewReader(data))
	if err != nil {
		return nil, read, err
	}
	data = nil
	out, ok := uprightJPEG(shrink(source, 320), orientation)
	if !ok {
		return nil, read, errors.New("photo thumbnail unavailable")
	}
	return out, read, nil
}

// readAll reads the whole file, stopping at deadline. A failure returns what was read.
func (j posterJob) readAll(deadline time.Time) ([]byte, error) {
	data := make([]byte, 0, j.size)
	for int64(len(data)) < j.size {
		if time.Now().After(deadline) {
			return data, errors.New("photo read timed out")
		}
		part, err := j.read(int64(len(data)), min(j.chunk(), j.size-int64(len(data))))
		if err != nil || len(part) == 0 {
			return data, fmt.Errorf("photo read failed")
		}
		data = append(data, part...)
	}
	return data, nil
}

// shrink averages a few samples per output pixel, so a large photo costs about as much as a small one.
func shrink(source image.Image, limit int) image.Image {
	bounds := source.Bounds()
	w, h := bounds.Dx(), bounds.Dy()
	if w <= limit && h <= limit {
		return source
	}
	scale := float64(max(w, h)) / float64(limit)
	dw, dh := max(1, int(float64(w)/scale)), max(1, int(float64(h)/scale))
	target := image.NewRGBA(image.Rect(0, 0, dw, dh))
	const samples = 4
	for y := 0; y < dh; y++ {
		for x := 0; x < dw; x++ {
			var r, g, b, a, n uint32
			for sy := 0; sy < samples; sy++ {
				for sx := 0; sx < samples; sx++ {
					px := bounds.Min.X + min(w-1, int((float64(x)+(float64(sx)+0.5)/samples)*scale))
					py := bounds.Min.Y + min(h-1, int((float64(y)+(float64(sy)+0.5)/samples)*scale))
					cr, cg, cb, ca := source.At(px, py).RGBA()
					r, g, b, a, n = r+cr>>8, g+cg>>8, b+cb>>8, a+ca>>8, n+1
				}
			}
			i := target.PixOffset(x, y)
			target.Pix[i], target.Pix[i+1], target.Pix[i+2], target.Pix[i+3] = uint8(r/n), uint8(g/n), uint8(b/n), uint8(a/n)
		}
	}
	return target
}
