package main

import (
	"context"
	"encoding/json"
	"errors"
	"io"
	"os/exec"
	"time"
)

// An iPhone's HEIC keeps its picture as a grid of identical tiles (48 of 512x512
// at 12 MP) and, beside them, a small whole thumbnail (320x240, about 8-16 KB).
// FFmpeg presents each as its own stream and its first video stream is one tile,
// so a cover must name the thumbnail: asking for the first stream makes a cover
// of one corner of the photo. Decoding the thumbnail costs about 110 ms on gen8
// and needs none of the tiles.
//
// FFprobe and FFmpeg still walk the whole file: measured on gen8 they read 11-26 MB
// for a 2-3 MB photo whatever the probe limits and read size, which through Leither
// would take 5-10 s. So the file is read once, into memory, and they read that.

// Larger HEICs keep their icon. Each worker holds at most one, and the demuxer's
// repeated reads of it must stay inside the job's 256 MiB read budget.
const heifHoldMax = 32 * 1024 * 1024

// heldHeifJob reads the file once and returns the job reading from that copy.
func heldHeifJob(job posterJob) (posterJob, error) {
	if job.size <= 0 || job.size > heifHoldMax {
		return job, coverFailure("budget")
	}
	whole, err := job.readAll(time.Now().Add(coverJobLimit))
	if err != nil {
		return job, coverFailure("read")
	}
	job.read = func(start, count int64) ([]byte, error) {
		if start >= int64(len(whole)) {
			return nil, io.EOF
		}
		return whole[start:min(start+count, int64(len(whole)))], nil
	}
	return job, nil
}

type heifStream struct {
	Index  int `json:"index"`
	Width  int `json:"width"`
	Height int `json:"height"`
}

// heifCoverStreamIndex picks the smallest stream that is not a tile. Tiles are
// recognised by sharing their size, so a file with a single image and no grid
// answers that image. A grid with no thumbnail answers false: the file keeps its
// icon, because the FFmpeg arguments here cannot rebuild a grid (a tested -vf
// over the default mapping still yields one tile).
func heifCoverStreamIndex(streams []heifStream) (int, bool) {
	sizes := map[[2]int]int{}
	for _, s := range streams {
		sizes[[2]int{s.Width, s.Height}]++
	}
	best, bestArea := 0, 0
	for _, s := range streams {
		if s.Width <= 0 || s.Height <= 0 || sizes[[2]int{s.Width, s.Height}] > 1 {
			continue
		}
		if area := s.Width * s.Height; bestArea == 0 || area < bestArea {
			best, bestArea = s.Index, area
		}
	}
	return best, bestArea > 0
}

// heifCoverStream asks FFprobe, over the same loopback endpoint and with the
// same input limits as the decode, which stream holds this file's cover.
func (p *posterCache) heifCoverStream(ctx context.Context, input string) (int, error) {
	args := append([]string{"-hide_banner", "-loglevel", "error"}, coverInputLimits...)
	args = append(args, "-f", "mov", "-enable_drefs", "0", "-show_entries", "stream=index,width,height", "-of", "json", input)
	out, err := exec.CommandContext(ctx, p.ffprobe, args...).Output()
	if err != nil {
		return 0, err
	}
	var probe struct {
		Streams []heifStream `json:"streams"`
	}
	if err := json.Unmarshal(out, &probe); err != nil {
		return 0, err
	}
	index, ok := heifCoverStreamIndex(probe.Streams)
	if !ok {
		return 0, errors.New("no thumbnail stream")
	}
	return index, nil
}
