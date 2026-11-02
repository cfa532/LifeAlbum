// Command wechat-ingester builds a durable, portable archive of a local WeChat
// desktop install: conversations as text with their media attached, preserved
// before WeChat's own cleanup removes undownloaded media. It runs locally on
// the machine that hosts WeChat (macOS or Windows); it uses no network.
//
// Subcommands:
//
//	scan          inventory the local WeChat data (no key needed)
//	ingest        incremental decrypt + archive (needs the account key)
//	status        show archive + high-water progress
//	deobfuscate   decode WeChat image .dat files to normal images (no key)
package main

import (
	"encoding/hex"
	"fmt"
	"os"
	"path/filepath"
	"strings"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/db"
	"wechat-ingester/internal/key"
	"wechat-ingester/internal/lepan"
	"wechat-ingester/internal/media"
	"wechat-ingester/internal/pipeline"
	"wechat-ingester/internal/source"
	"wechat-ingester/internal/state"
	"wechat-ingester/internal/wechat"
)

func main() {
	if len(os.Args) < 2 {
		usage()
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "scan":
		err = cmdScan(os.Args[2:])
	case "ingest":
		err = cmdIngest(os.Args[2:])
	case "status":
		err = cmdStatus(os.Args[2:])
	case "extract":
		err = cmdExtract(os.Args[2:])
	case "inspect":
		err = cmdInspect(os.Args[2:])
	case "decrypt":
		err = cmdDecrypt(os.Args[2:])
	case "media":
		err = cmdMedia(os.Args[2:])
	case "datdecode":
		err = cmdDatDecode(os.Args[2:])
	case "wxgf":
		err = cmdWxgf(os.Args[2:])
	case "deobfuscate", "deobf":
		err = cmdDeobfuscate(os.Args[2:])
	case "-h", "--help", "help":
		usage()
		return
	default:
		fmt.Fprintf(os.Stderr, "unknown command %q\n\n", os.Args[1])
		usage()
		os.Exit(2)
	}
	if err != nil {
		fmt.Fprintln(os.Stderr, "error:", err)
		os.Exit(1)
	}
}

func usage() {
	fmt.Fprint(os.Stderr, `wechat-ingester — local WeChat chat archiver

usage:
  wechat-ingester scan        [-container DIR] [-account WXID]
  wechat-ingester ingest      [-container DIR] [-account WXID] [-archive DIR] [-state DIR] [-batch N] [-chatlog BIN]
  wechat-ingester status      [-archive DIR] [-state DIR] [-account WXID]
  wechat-ingester inspect     -key HEX [-container DIR] [-account WXID]
  wechat-ingester decrypt     -key HEX -db PATH -out PATH
  wechat-ingester wxgf        -in FILE(.wxgf|.dat) -out OUT.jpg [-ffmpeg BIN] [-aeskey K -xor HEX]
  wechat-ingester deobfuscate SRC(.dat|dir) OUTDIR

The key is the account's raw SQLCipher key as 64 hex chars (see README: the
chatlog key step). All subcommands run locally and use no network.
`)
}

// parseKey accepts a 64-hex-char raw key, optionally wrapped as x'...'.
func parseKey(s string) ([]byte, error) {
	s = strings.TrimSpace(s)
	s = strings.TrimPrefix(s, "x'")
	s = strings.TrimPrefix(s, "0x")
	s = strings.TrimSuffix(s, "'")
	k, err := hex.DecodeString(s)
	if err != nil {
		return nil, fmt.Errorf("key: expected 64 hex chars: %w", err)
	}
	if len(k) != 32 {
		return nil, fmt.Errorf("key: expected 32 bytes (64 hex chars), got %d", len(k))
	}
	return k, nil
}

// buildBackend returns a live CLI backend when a Leither binary is given,
// otherwise the no-op Pending backend (local archive only, no node calls).
func buildBackend(leitherBin, nodeID string) lepan.Backend {
	if leitherBin != "" {
		return lepan.NewCLIBackend(leitherBin, nodeID)
	}
	return lepan.Pending{}
}

func cmdExtract(args []string) error {
	def := DefaultConfig()
	fs := newFlags("extract")
	keysPath := fs.String("keys", "", "wxkey config.json (salt->key map)")
	dbdir := fs.String("dbdir", "", "db_storage directory (else use -container/-account)")
	msgdir := fs.String("msgdir", "", "msg/ directory (default: sibling of db_storage)")
	owner := fs.String("owner", "", "account wxid for self-message detection")
	container := fs.String("container", "", "override WeChat data root")
	account := fs.String("account", "", "account wxid")
	archiveRoot := fs.String("archive", def.ArchiveRoot, "archive output directory")
	imageAES := fs.String("imageaes", "", "16-char image AES key (wxkey image-key .key)")
	imageXor := fs.Int("imagexor", -1, "image XOR byte 0-255 (wxkey image-key .xor_key)")
	leitherBin := fs.String("leither", "", "path to the Leither binary on the node (enables LePan upload)")
	nodeID := fs.String("node", "", "node id for share links (else getvar hostid)")
	ffmpegBin := fs.String("ffmpeg", "ffmpeg", "ffmpeg binary for wxgf→JPEG transcode (empty to disable)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *keysPath == "" {
		return fmt.Errorf("extract: -keys (wxkey config.json) is required")
	}
	var img wechat.ImageKey
	if *imageAES != "" {
		img.AES = []byte(*imageAES)
	}
	if *imageXor >= 0 && *imageXor <= 255 {
		img.XOR = byte(*imageXor)
	}
	dbDir, msgDir, ownerID := *dbdir, *msgdir, *owner
	if dbDir == "" {
		cont, err := source.Locate(*container)
		if err != nil {
			return err
		}
		acct, err := cont.Select(*account)
		if err != nil {
			return err
		}
		dbDir, msgDir, ownerID = acct.DBDir, acct.MsgDir, acct.WxID
	}
	if msgDir == "" {
		msgDir = filepath.Join(filepath.Dir(dbDir), "msg")
	}
	keys, err := wechat.LoadKeyMap(*keysPath)
	if err != nil {
		return err
	}
	sum, err := wechat.Extract(dbDir, msgDir, keys, ownerID, *archiveRoot, buildBackend(*leitherBin, *nodeID), nil, img, *ffmpegBin)
	if err != nil {
		return err
	}
	fmt.Printf("extracted %d conversations, %d messages; media: %d stored (%d wxgf) → %s\n",
		sum.Conversations, sum.Messages, sum.MediaStored, sum.MediaWxgf, *archiveRoot)
	return nil
}

func cmdInspect(args []string) error {
	fs := newFlags("inspect")
	keyHex := fs.String("key", "", "raw SQLCipher key (64 hex chars)")
	container := fs.String("container", "", "override WeChat data root")
	account := fs.String("account", "", "account wxid")
	if err := fs.Parse(args); err != nil {
		return err
	}
	k, err := parseKey(*keyHex)
	if err != nil {
		return err
	}
	cont, err := source.Locate(*container)
	if err != nil {
		return err
	}
	acct, err := cont.Select(*account)
	if err != nil {
		return err
	}
	work, err := os.MkdirTemp("", "wci-inspect-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)
	reports, err := db.Inspect(db.Options{DBDir: acct.DBDir, Key: k, WorkDir: work})
	if err != nil {
		return err
	}
	for _, r := range reports {
		fmt.Printf("\n=== %s ===\n", r.DB)
		for _, t := range r.Tables {
			fmt.Printf("  %-28s %8d rows  cols: %s\n", t.Name, t.Rows, strings.Join(t.Columns, ","))
		}
	}
	return nil
}

func cmdDecrypt(args []string) error {
	fs := newFlags("decrypt")
	keyHex := fs.String("key", "", "raw SQLCipher key (64 hex chars)")
	dbPath := fs.String("db", "", "encrypted .db to decrypt")
	out := fs.String("out", "", "output plaintext .db path")
	if err := fs.Parse(args); err != nil {
		return err
	}
	k, err := parseKey(*keyHex)
	if err != nil {
		return err
	}
	if *dbPath == "" || *out == "" {
		return fmt.Errorf("decrypt: -db and -out are required")
	}
	if err := db.DecryptToFile(*dbPath, *out, k); err != nil {
		return err
	}
	fmt.Printf("decrypted %s -> %s\n", *dbPath, *out)
	return nil
}

func cmdScan(args []string) error {
	fs := newFlags("scan")
	container := fs.String("container", "", "override WeChat data root")
	account := fs.String("account", "", "account wxid (default: the only one)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	rep, err := pipeline.Scan(*container, *account)
	if err != nil {
		return err
	}
	fmt.Printf("WeChat data root: %s\n", rep.Root)
	fmt.Printf("Account:          %s\n", rep.Account)
	fmt.Printf("WeChat version:   %s\n", orNA(rep.Version))
	fmt.Println("\nDatabases:")
	for _, d := range rep.DBFiles {
		enc := "plaintext"
		if d.Encrypted {
			enc = "ENCRYPTED"
		}
		fmt.Printf("  %-40s %10d  %s\n", d.Name, d.Size, enc)
	}
	fmt.Println("\nMedia on disk (preservable now):")
	for dir, n := range rep.MediaByDir {
		fmt.Printf("  %-10s %6d files  %10d bytes\n", dir, n, rep.MediaBytes[dir])
	}
	fmt.Printf("\n.dat images: %d legacy(decodable), %d keyed(V1/V2), %d other\n",
		rep.DatLegacy, rep.DatKeyed, rep.DatOther)
	return nil
}

func cmdIngest(args []string) error {
	def := DefaultConfig()
	fs := newFlags("ingest")
	container := fs.String("container", "", "override WeChat data root")
	account := fs.String("account", "", "account wxid (default: the only one)")
	archiveRoot := fs.String("archive", def.ArchiveRoot, "archive output directory")
	stateDir := fs.String("state", defaultStateDir(), "progress/state directory")
	batch := fs.Int("batch", def.Batch, "messages per incremental batch")
	chatlogBin := fs.String("chatlog", "", "path to the chatlog key helper")
	if err := fs.Parse(args); err != nil {
		return err
	}
	keys := key.NewFileStore(*stateDir, key.Chatlog{Bin: *chatlogBin})
	rep, err := pipeline.Ingest(*container, *account, *archiveRoot, *stateDir, keys, *batch)
	if err != nil {
		return err
	}
	fmt.Printf("ingested account %s: %d new messages, %d media stored, %d missing, %d conversations\n",
		rep.Account, rep.NewMessages, rep.MediaStored, rep.MediaMissing, rep.Conversations)
	return nil
}

func cmdStatus(args []string) error {
	def := DefaultConfig()
	fs := newFlags("status")
	archiveRoot := fs.String("archive", def.ArchiveRoot, "archive output directory")
	stateDir := fs.String("state", defaultStateDir(), "progress/state directory")
	account := fs.String("account", "", "account wxid")
	if err := fs.Parse(args); err != nil {
		return err
	}
	hwPath := filepath.Join(*stateDir, *account+".highwater.json")
	hw, err := state.Load(hwPath, *account, "")
	if err != nil {
		return err
	}
	fmt.Printf("state file: %s\n", hwPath)
	fmt.Printf("last updated: %s\n", hw.UpdatedAt)
	fmt.Printf("high-water marks: %d sources\n", len(hw.Seqs))
	for k, v := range hw.Seqs {
		fmt.Printf("  %-30s %d\n", k, v)
	}
	convDir := filepath.Join(*archiveRoot, "conversations")
	if entries, err := os.ReadDir(convDir); err == nil {
		fmt.Printf("\narchive conversations: %d\n", len(entries))
	}
	return nil
}

func cmdMedia(args []string) error {
	fs := newFlags("media")
	msgdir := fs.String("msgdir", "", "msg/ directory")
	suffix := fs.String("suffix", "", "conversation hash (the Msg_<suffix> / attach folder name)")
	archiveRoot := fs.String("archive", DefaultConfig().ArchiveRoot, "archive output directory")
	aes := fs.String("imageaes", "", "16-char image AES key (wxkey image-key .key)")
	xor := fs.Int("imagexor", -1, "image XOR byte 0-255 (wxkey image-key .xor_key)")
	leitherBin := fs.String("leither", "", "path to the Leither binary on the node (enables LePan upload)")
	nodeID := fs.String("node", "", "node id for share links (else getvar hostid)")
	ffmpegBin := fs.String("ffmpeg", "ffmpeg", "ffmpeg binary for wxgf→JPEG transcode (empty to disable)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *msgdir == "" || *suffix == "" {
		return fmt.Errorf("media: -msgdir and -suffix are required")
	}
	var img wechat.ImageKey
	if *aes != "" {
		img.AES = []byte(*aes)
	}
	if *xor >= 0 && *xor <= 255 {
		img.XOR = byte(*xor)
	}
	arc, err := archive.Open(*archiveRoot)
	if err != nil {
		return err
	}
	sum := &wechat.Summary{}
	ents := wechat.BackupConversationMedia(arc, *msgdir, *suffix, img, buildBackend(*leitherBin, *nodeID), sum, *ffmpegBin)
	byFmt := map[string]int{}
	previews := 0
	for _, e := range ents {
		byFmt[e.Format]++
		if e.Preview != "" {
			previews++
		}
	}
	fmt.Printf("media: %d files stored (%d wxgf, %d jpg previews) → %s\n",
		sum.MediaStored, sum.MediaWxgf, previews, *archiveRoot)
	fmt.Printf("by format: %v\n", byFmt)
	return nil
}

func cmdDatDecode(args []string) error {
	fs := newFlags("datdecode")
	in := fs.String("in", "", "a WeChat 4.0/4.1 image .dat file")
	out := fs.String("out", "", "write decoded image here (optional)")
	xorHex := fs.String("xor", "", "image XOR key byte in hex (else derived from the file)")
	aesKey := fs.String("aeskey", "", "16-char header AES key (wxkey image-key .key; required on 4.1.x)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *in == "" {
		return fmt.Errorf("datdecode: -in is required")
	}
	data, err := os.ReadFile(*in)
	if err != nil {
		return err
	}
	if !wechat.IsDatV4(data) {
		return fmt.Errorf("datdecode: %s is not a WeChat 4.0 .dat", *in)
	}
	var xorKey byte
	if *xorHex != "" {
		b, err := hex.DecodeString(strings.TrimPrefix(*xorHex, "0x"))
		if err != nil || len(b) != 1 {
			return fmt.Errorf("datdecode: -xor must be one hex byte")
		}
		xorKey = b[0]
	} else if k, ok := wechat.DeriveXorKey(data); ok {
		xorKey = k
	} else {
		return fmt.Errorf("datdecode: could not derive XOR key (not a JPEG tail?); pass -xor from `wxkey image-key`")
	}
	var ak []byte
	if *aesKey != "" {
		ak = []byte(*aesKey)
	}
	img, ext, err := wechat.DecodeDatV4(data, ak, xorKey)
	if err != nil {
		return err
	}
	fmt.Printf("decoded: type=%s size=%d bytes xorKey=0x%02x\n", ext, len(img), xorKey)
	if *out != "" {
		if err := os.WriteFile(*out, img, 0o600); err != nil {
			return err
		}
		fmt.Printf("wrote %s\n", *out)
	}
	return nil
}

func cmdWxgf(args []string) error {
	fs := newFlags("wxgf")
	in := fs.String("in", "", "a wxgf file, or a WeChat .dat that decodes to wxgf")
	out := fs.String("out", "", "write the transcoded JPEG here")
	ffmpegBin := fs.String("ffmpeg", "ffmpeg", "ffmpeg binary")
	aesKey := fs.String("aeskey", "", "16-char header AES key (when -in is a .dat)")
	xorHex := fs.String("xor", "", "image XOR byte in hex (when -in is a .dat)")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *in == "" || *out == "" {
		return fmt.Errorf("wxgf: -in and -out are required")
	}
	data, err := os.ReadFile(*in)
	if err != nil {
		return err
	}
	// If given a .dat, decode it first to reveal the wxgf payload.
	if wechat.IsDatV4(data) {
		var ak []byte
		if *aesKey != "" {
			ak = []byte(*aesKey)
		}
		var xorKey byte
		if *xorHex != "" {
			b, herr := hex.DecodeString(strings.TrimPrefix(*xorHex, "0x"))
			if herr != nil || len(b) != 1 {
				return fmt.Errorf("wxgf: -xor must be one hex byte")
			}
			xorKey = b[0]
		} else if k, ok := wechat.DeriveXorKey(data); ok {
			xorKey = k
		}
		dec, _, derr := wechat.DecodeDatV4(data, ak, xorKey)
		if derr != nil {
			return derr
		}
		data = dec
	}
	if !wechat.IsWxgf(data) {
		return fmt.Errorf("wxgf: %s is not a wxgf container (decode the .dat first)", *in)
	}
	info := wechat.ParseWxgfHeader(data)
	jpg, _, err := wechat.WxgfToImage(data, *ffmpegBin)
	if err != nil {
		return err
	}
	if err := os.WriteFile(*out, jpg, 0o600); err != nil {
		return err
	}
	fmt.Printf("wxgf v%d %dx%d → %s (%d bytes JPEG)\n", info.Version, info.Width, info.Height, *out, len(jpg))
	return nil
}

func cmdDeobfuscate(args []string) error {
	if len(args) != 2 {
		return fmt.Errorf("usage: wechat-ingester deobfuscate SRC OUTDIR")
	}
	src, outDir := args[0], args[1]
	if err := os.MkdirAll(outDir, 0o700); err != nil {
		return err
	}
	fi, err := os.Stat(src)
	if err != nil {
		return err
	}
	var done, skipped int
	walk := func(p string) {
		data, err := os.ReadFile(p)
		if err != nil {
			skipped++
			return
		}
		decoded, ext, err := media.DecodeDat(data)
		if err != nil {
			skipped++
			return
		}
		name := filepath.Base(p) + "." + ext
		if err := os.WriteFile(filepath.Join(outDir, name), decoded, 0o600); err != nil {
			skipped++
			return
		}
		done++
	}
	if fi.IsDir() {
		_ = filepath.WalkDir(src, func(p string, d os.DirEntry, err error) error {
			if err == nil && !d.IsDir() && hasDatExt(p) {
				walk(p)
			}
			return nil
		})
	} else {
		walk(src)
	}
	fmt.Printf("deobfuscated %d file(s), skipped %d (keyed/unrecognized)\n", done, skipped)
	return nil
}

func defaultStateDir() string {
	home, _ := os.UserHomeDir()
	return filepath.Join(home, ".lifealbum-wechat")
}

func orNA(s string) string {
	if s == "" {
		return "(unknown)"
	}
	return s
}

func hasDatExt(p string) bool {
	return len(p) >= 4 && (p[len(p)-4:] == ".dat" || p[len(p)-4:] == ".DAT")
}
