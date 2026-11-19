package main

import (
	"context"
	"crypto/sha256"
	"encoding/binary"
	"encoding/hex"
	"errors"
	"hash/crc32"
	"io"
	"os"
	"path"
	"sort"
	"strings"
	"sync"
	"time"
)

// A folder on a network drive is downloaded as a ZIP built while it streams. To let a download that
// broke off continue where it stopped, the archive has to be reproducible byte for byte: the same
// bytes at the same offsets every time it is generated, however many pieces it is asked for. That
// holds because
//
//   - the whole tree is listed first (names sorted) and every size and time fixed in a plan;
//   - files are stored, not compressed, so every entry's length is known from the plan alone;
//   - every record has a fixed layout (ZIP64 throughout, data descriptors after each file), so the
//     only value not known in advance is each file's CRC-32, and it sits at fixed places: the
//     descriptor after the file's data and the entry's record in the central directory.
//
// A request for any byte range then writes the records that overlap it, reading file data from the
// drive at the matching offset. CRC-32 is remembered as files are read (and at checkpoints inside
// large ones), so continuing late in a large archive does not read the beginning again.

const (
	zipDataChunk       = 512 * 1024
	zipCheckpointEvery = 8 * 1024 * 1024
	zipMaxEntries      = 150000
	zipMaxDepth        = 64

	zipLocalHeaderFixed   = 30
	zipCentralHeaderFixed = 46
	zipZip64LocalExtra    = 20 // header id, length, and two zeroed 8-byte sizes
	zipZip64CentralExtra  = 28 // header id, length, sizes and local header offset
	zipTimeExtra          = 9  // extended timestamp, modification time only
	zipDescriptorLength   = 24 // signature, CRC-32, two 8-byte sizes
	zipTailLength         = 56 + 20 + 22
)

// What a plan needs from a drive, so the byte layout can be built and checked without one.
type zipTree interface {
	Stat(directory string) (os.FileInfo, error)
	List(directory string) ([]os.FileInfo, error)
	Open(file string) (zipFile, error)
}

type zipFile interface {
	io.ReaderAt
	Stat() (os.FileInfo, error)
	Close() error
}

type zipEntry struct {
	name      string // in the archive; a folder ends in "/"
	source    string // on the drive; files only
	size      int64
	modified  time.Time
	mode      os.FileMode
	version   string
	dir       bool
	offset    int64 // of the local header
	headerLen int64
	cdOffset  int64 // of the central directory record
}

type zipCheckpoint struct {
	at  int64
	crc uint32
}

// What is known about a file's CRC-32. Guarded by its own lock, which is also held while one is being
// worked out, so two requests asking for the same file's CRC read it once.
type zipCRC struct {
	mu     sync.Mutex
	known  bool
	value  uint32
	points []zipCheckpoint
}

type zipPlan struct {
	entries  []zipEntry
	crcs     []zipCRC
	cdOffset int64
	cdSize   int64
	total    int64
	etag     string
	modified time.Time
}

// What a stream asks of its caller: permission to continue, and a beat for every chunk written.
type zipHooks struct {
	check    func() error
	progress func()
}

func (h zipHooks) step() error {
	if h.check != nil {
		if err := h.check(); err != nil {
			return err
		}
	}
	if h.progress != nil {
		h.progress()
	}
	return nil
}

var errZipTooLarge = errors.New("lifedrive.share.too_large")

func (e *zipEntry) flags() uint16 {
	if e.dir {
		return 0x0800
	}
	return 0x0808 // names are UTF-8; sizes and CRC follow the data
}

func dosTimeDate(t time.Time) (uint16, uint16) {
	t = t.UTC()
	if t.Year() < 1980 {
		return 0, 1<<5 | 1
	}
	return uint16(t.Hour())<<11 | uint16(t.Minute())<<5 | uint16(t.Second()/2),
		uint16(t.Year()-1980)<<9 | uint16(t.Month())<<5 | uint16(t.Day())
}

func putTimeExtra(b []byte, t time.Time) {
	le := binary.LittleEndian
	le.PutUint16(b[0:], 0x5455)
	le.PutUint16(b[2:], 5)
	b[4] = 1 // modification time present
	le.PutUint32(b[5:], uint32(t.Unix()))
}

func (e *zipEntry) localExtra() int {
	if e.dir {
		return zipTimeExtra
	}
	return zipZip64LocalExtra + zipTimeExtra
}

func (e *zipEntry) localHeader() []byte {
	le := binary.LittleEndian
	extra := e.localExtra()
	b := make([]byte, zipLocalHeaderFixed+len(e.name)+extra)
	le.PutUint32(b[0:], 0x04034b50)
	le.PutUint16(b[4:], 45)
	le.PutUint16(b[6:], e.flags())
	// Stored. The CRC is zero here and in the descriptor after the data.
	dt, dd := dosTimeDate(e.modified)
	le.PutUint16(b[10:], dt)
	le.PutUint16(b[12:], dd)
	if !e.dir {
		le.PutUint32(b[18:], 0xFFFFFFFF)
		le.PutUint32(b[22:], 0xFFFFFFFF)
	}
	le.PutUint16(b[26:], uint16(len(e.name)))
	le.PutUint16(b[28:], uint16(extra))
	copy(b[zipLocalHeaderFixed:], e.name)
	x := b[zipLocalHeaderFixed+len(e.name):]
	if !e.dir {
		le.PutUint16(x[0:], 1)
		le.PutUint16(x[2:], 16) // the two sizes, left zero: they follow in the descriptor
		x = x[zipZip64LocalExtra:]
	}
	putTimeExtra(x, e.modified)
	return b
}

func (e *zipEntry) descriptor(crc uint32) []byte {
	le := binary.LittleEndian
	b := make([]byte, zipDescriptorLength)
	le.PutUint32(b[0:], 0x08074b50)
	le.PutUint32(b[4:], crc)
	le.PutUint64(b[8:], uint64(e.size))
	le.PutUint64(b[16:], uint64(e.size))
	return b
}

func (e *zipEntry) centralHeader(crc uint32) []byte {
	le := binary.LittleEndian
	extra := zipZip64CentralExtra + zipTimeExtra
	b := make([]byte, zipCentralHeaderFixed+len(e.name)+extra)
	le.PutUint32(b[0:], 0x02014b50)
	le.PutUint16(b[4:], 3<<8|45) // made on Unix, so the permissions below are read
	le.PutUint16(b[6:], 45)
	le.PutUint16(b[8:], e.flags())
	dt, dd := dosTimeDate(e.modified)
	le.PutUint16(b[12:], dt)
	le.PutUint16(b[14:], dd)
	le.PutUint32(b[16:], crc)
	le.PutUint32(b[20:], 0xFFFFFFFF)
	le.PutUint32(b[24:], 0xFFFFFFFF)
	le.PutUint16(b[28:], uint16(len(e.name)))
	le.PutUint16(b[30:], uint16(extra))
	unix := uint32(e.mode.Perm())
	if e.dir {
		unix |= 0040000
		le.PutUint32(b[38:], unix<<16|0x10)
	} else {
		unix |= 0100000
		le.PutUint32(b[38:], unix<<16)
	}
	le.PutUint32(b[42:], 0xFFFFFFFF)
	copy(b[zipCentralHeaderFixed:], e.name)
	x := b[zipCentralHeaderFixed+len(e.name):]
	le.PutUint16(x[0:], 1)
	le.PutUint16(x[2:], 24)
	size := uint64(e.size)
	if e.dir {
		size = 0
	}
	le.PutUint64(x[4:], size)
	le.PutUint64(x[12:], size)
	le.PutUint64(x[20:], uint64(e.offset))
	putTimeExtra(x[zipZip64CentralExtra:], e.modified)
	return b
}

func (p *zipPlan) tail() []byte {
	le := binary.LittleEndian
	b := make([]byte, zipTailLength)
	count := uint64(len(p.entries))
	le.PutUint32(b[0:], 0x06064b50) // ZIP64 end of central directory
	le.PutUint64(b[4:], 44)
	le.PutUint16(b[12:], 45)
	le.PutUint16(b[14:], 45)
	le.PutUint64(b[24:], count)
	le.PutUint64(b[32:], count)
	le.PutUint64(b[40:], uint64(p.cdSize))
	le.PutUint64(b[48:], uint64(p.cdOffset))
	le.PutUint32(b[56:], 0x07064b50) // its locator
	le.PutUint64(b[64:], uint64(p.cdOffset+p.cdSize))
	le.PutUint32(b[72:], 1)
	le.PutUint32(b[76:], 0x06054b50) // end of central directory, every field deferred to ZIP64
	le.PutUint16(b[84:], 0xFFFF)
	le.PutUint16(b[86:], 0xFFFF)
	le.PutUint32(b[88:], 0xFFFFFFFF)
	le.PutUint32(b[92:], 0xFFFFFFFF)
	return b
}

// buildZipPlan lists the tree under root once and fixes the archive's layout. root's own name becomes
// the archive's top folder. check runs before each folder, so a revoked share stops the listing.
func buildZipPlan(tree zipTree, root, rootName string, check func() error) (*zipPlan, error) {
	plan := &zipPlan{}
	digest := sha256.New()
	var walk func(full, name string, depth int, info os.FileInfo) error
	walk = func(full, name string, depth int, info os.FileInfo) error {
		if check != nil {
			if err := check(); err != nil {
				return err
			}
		}
		if depth > zipMaxDepth || len(plan.entries) >= zipMaxEntries {
			return errZipTooLarge
		}
		plan.entries = append(plan.entries, zipEntry{name: name + "/", modified: info.ModTime(), mode: info.Mode(), dir: true})
		children, err := tree.List(full)
		if err != nil {
			return err
		}
		sort.Slice(children, func(i, j int) bool { return children[i].Name() < children[j].Name() })
		for _, child := range children {
			if strings.HasPrefix(child.Name(), ".") || !networkComponent(child.Name()) || child.Mode()&os.ModeSymlink != 0 {
				continue
			}
			source, relative := path.Join(full, child.Name()), name+"/"+child.Name()
			switch {
			case child.IsDir():
				if err := walk(source, relative, depth+1, child); err != nil {
					return err
				}
			case child.Mode().IsRegular():
				if len(plan.entries) >= zipMaxEntries {
					return errZipTooLarge
				}
				plan.entries = append(plan.entries, zipEntry{name: relative, source: source, size: child.Size(),
					modified: child.ModTime(), mode: child.Mode(), version: networkVersion(child)})
			}
		}
		return nil
	}
	info, err := tree.Stat(root)
	if err != nil || !info.IsDir() {
		return nil, errors.New("folder unavailable")
	}
	if err := walk(root, rootName, 0, info); err != nil {
		return nil, err
	}
	var offset int64
	for i := range plan.entries {
		e := &plan.entries[i]
		e.offset = offset
		e.headerLen = int64(zipLocalHeaderFixed + len(e.name) + e.localExtra())
		offset += e.headerLen
		if !e.dir {
			offset += e.size + zipDescriptorLength
		}
		if e.modified.After(plan.modified) {
			plan.modified = e.modified
		}
		digest.Write([]byte(e.name))
		digest.Write([]byte{0})
		digest.Write([]byte(e.version))
		digest.Write([]byte{0})
		digest.Write([]byte(e.modified.UTC().Format(time.RFC3339Nano)))
		digest.Write([]byte{0})
	}
	plan.cdOffset = offset
	for i := range plan.entries {
		e := &plan.entries[i]
		e.cdOffset = offset
		offset += int64(zipCentralHeaderFixed + len(e.name) + zipZip64CentralExtra + zipTimeExtra)
	}
	plan.cdSize = offset - plan.cdOffset
	plan.total = offset + zipTailLength
	plan.crcs = make([]zipCRC, len(plan.entries))
	for i := range plan.entries {
		if plan.entries[i].dir {
			plan.crcs[i].known = true // nothing to hash: a folder's CRC is zero
		}
	}
	plan.etag = `"` + hex.EncodeToString(digest.Sum(nil))[:32] + `"`
	return plan, nil
}

var crcTable = crc32.IEEETable

// writeRange writes the archive's bytes in [start, stop). Everything before start is skipped without
// being read, except where a CRC-32 that is needed later is not yet known.
func (p *zipPlan) writeRange(ctx context.Context, tree zipTree, out io.Writer, start, stop int64, hooks zipHooks) error {
	emit := func(segment []byte, at int64) error {
		lo, hi := max(start, at), min(stop, at+int64(len(segment)))
		if lo >= hi {
			return nil
		}
		_, err := out.Write(segment[lo-at : hi-at])
		return err
	}
	overlaps := func(from, to int64) bool { return max(start, from) < min(stop, to) }
	for i := range p.entries {
		e := &p.entries[i]
		if e.offset >= stop {
			break
		}
		if overlaps(e.offset, e.offset+e.headerLen) {
			if err := emit(e.localHeader(), e.offset); err != nil {
				return err
			}
		}
		if e.dir {
			continue
		}
		dataStart := e.offset + e.headerLen
		dataEnd := dataStart + e.size
		if overlaps(dataStart, dataEnd) {
			from, to := max(start, dataStart)-dataStart, min(stop, dataEnd)-dataStart
			if err := p.streamFile(ctx, tree, i, from, to, out, hooks); err != nil {
				return err
			}
		}
		if overlaps(dataEnd, dataEnd+zipDescriptorLength) {
			crc, err := p.crcOf(ctx, tree, i, hooks)
			if err != nil {
				return err
			}
			if err := emit(e.descriptor(crc), dataEnd); err != nil {
				return err
			}
		}
	}
	for i := range p.entries {
		e := &p.entries[i]
		length := int64(zipCentralHeaderFixed + len(e.name) + zipZip64CentralExtra + zipTimeExtra)
		if e.cdOffset >= stop {
			break
		}
		if !overlaps(e.cdOffset, e.cdOffset+length) {
			continue
		}
		crc, err := p.crcOf(ctx, tree, i, hooks)
		if err != nil {
			return err
		}
		if err := emit(e.centralHeader(crc), e.cdOffset); err != nil {
			return err
		}
	}
	return emit(p.tail(), p.cdOffset+p.cdSize)
}

// openChecked opens an entry's file and refuses it if it is no longer the one the plan was made from.
func openChecked(tree zipTree, e *zipEntry) (zipFile, error) {
	file, err := tree.Open(e.source)
	if err != nil {
		return nil, err
	}
	info, err := file.Stat()
	if err != nil {
		file.Close()
		return nil, err
	}
	if !info.Mode().IsRegular() || networkVersion(info) != e.version {
		file.Close()
		return nil, errors.New("file changed")
	}
	return file, nil
}

func stillSame(file zipFile, e *zipEntry) error {
	info, err := file.Stat()
	if err != nil {
		return err
	}
	if networkVersion(info) != e.version {
		return errors.New("file changed")
	}
	return nil
}

// A file can name its own read sizes. Network-drive files keep 512 KiB chunks in 128 KiB SMB reads.
type readGeometry interface{ readGeometry() (chunk, piece int) }

// readSpan reads [from, to) of a file in chunks, handing each to use.
func readSpan(ctx context.Context, file zipFile, from, to int64, hooks zipHooks, use func(chunk []byte, at int64) error) error {
	chunk, piece := zipDataChunk, 128*1024
	if g, ok := file.(readGeometry); ok {
		chunk, piece = g.readGeometry()
	}
	buffer := make([]byte, chunk)
	for at := from; at < to; {
		if err := ctx.Err(); err != nil {
			return err
		}
		if err := hooks.step(); err != nil {
			return err
		}
		count := min(int64(len(buffer)), to-at)
		n, err := readAtPieces(file, buffer[:count], at, piece, 8)
		if err != nil && !errors.Is(err, io.EOF) {
			return err
		}
		if int64(n) != count {
			return io.ErrUnexpectedEOF
		}
		if err := use(buffer[:n], at); err != nil {
			return err
		}
		at += int64(n)
	}
	return nil
}

// streamFile writes [from, to) of file i's data. A CRC-32 is kept as it goes, so a stream that reaches
// the end of the file leaves it known, and one that does not leaves checkpoints to continue from.
func (p *zipPlan) streamFile(ctx context.Context, tree zipTree, i int, from, to int64, out io.Writer, hooks zipHooks) error {
	e, c := &p.entries[i], &p.crcs[i]
	file, err := openChecked(tree, e)
	if err != nil {
		return err
	}
	defer file.Close()
	c.mu.Lock()
	known := c.known
	var at int64
	var running uint32
	for _, point := range c.points {
		if point.at <= from && point.at >= at {
			at, running = point.at, point.crc
		}
	}
	c.mu.Unlock()
	// The CRC at the point this write starts is needed only to finish the file's CRC, and only when
	// this write will reach the file's end. Hashing from the nearest checkpoint costs at most the
	// distance between checkpoints.
	track := !known && (from == 0 || to == e.size)
	if track && from > at {
		if err := readSpan(ctx, file, at, from, hooks, func(chunk []byte, _ int64) error {
			running = crc32.Update(running, crcTable, chunk)
			return nil
		}); err != nil {
			return err
		}
	}
	if from == 0 {
		running = 0
	}
	last := from
	err = readSpan(ctx, file, from, to, hooks, func(chunk []byte, offset int64) error {
		if _, err := out.Write(chunk); err != nil {
			return err
		}
		if track {
			running = crc32.Update(running, crcTable, chunk)
			end := offset + int64(len(chunk))
			if end-last >= zipCheckpointEvery && end < e.size {
				last = end
				c.mu.Lock()
				c.points = append(c.points, zipCheckpoint{at: end, crc: running})
				c.mu.Unlock()
			}
		}
		return nil
	})
	if err != nil {
		return err
	}
	if err := stillSame(file, e); err != nil {
		return err
	}
	if track && to == e.size {
		c.mu.Lock()
		c.known, c.value, c.points = true, running, nil
		c.mu.Unlock()
	}
	return nil
}

// crcOf is the CRC-32 of file i, read from the drive if no stream has finished it yet.
func (p *zipPlan) crcOf(ctx context.Context, tree zipTree, i int, hooks zipHooks) (uint32, error) {
	e, c := &p.entries[i], &p.crcs[i]
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.known {
		return c.value, nil
	}
	file, err := openChecked(tree, e)
	if err != nil {
		return 0, err
	}
	defer file.Close()
	var at int64
	var running uint32
	for _, point := range c.points {
		if point.at >= at {
			at, running = point.at, point.crc
		}
	}
	if err := readSpan(ctx, file, at, e.size, hooks, func(chunk []byte, _ int64) error {
		running = crc32.Update(running, crcTable, chunk)
		return nil
	}); err != nil {
		return 0, err
	}
	if err := stillSame(file, e); err != nil {
		return 0, err
	}
	c.known, c.value, c.points = true, running, nil
	return running, nil
}

// warm works out the CRC-32 of every file that lies wholly before start and is not known yet, while
// the bytes from start are already flowing, so the central directory is not held up at the end.
func (p *zipPlan) warm(ctx context.Context, tree zipTree, start int64, hooks zipHooks) {
	for i := range p.entries {
		e := &p.entries[i]
		if e.dir || e.offset+e.headerLen+e.size > start {
			return
		}
		if _, err := p.crcOf(ctx, tree, i, hooks); err != nil {
			return
		}
	}
}
