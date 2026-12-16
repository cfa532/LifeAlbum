// Command wechat-ingester builds a durable, portable archive of a local WeChat
// desktop install: conversations as text with their media attached, preserved
// before WeChat's own cleanup removes undownloaded media. Extraction runs
// locally on the machine that hosts WeChat (macOS or Windows). The only network
// use is the optional node transport: `push` (on the computer) ships a capture
// bundle to `serve` (on the node) over HTTPS so the ingester can run on the node
// as designed, and the LePan upload backend talks to the local Leither binary.
//
// Subcommands:
//
//	scan          inventory the local WeChat data (no key needed)
//	ingest        incremental decrypt + archive (needs the account key)
//	status        show archive + high-water progress
//	deobfuscate   decode WeChat image .dat files to normal images (no key)
//	wxgf          transcode a wxgf image to JPEG (needs ffmpeg)
//	push          ship a capture bundle to the node ingest endpoint (computer)
//	serve         run the node-side ingest endpoint (node)
package main

import (
	"archive/tar"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"io"
	"os"
	"path/filepath"
	"sort"
	"strings"
	"sync"
	"time"

	"wechat-ingester/internal/archive"
	"wechat-ingester/internal/chatarchive"
	"wechat-ingester/internal/db"
	"wechat-ingester/internal/key"
	"wechat-ingester/internal/lepan"
	"wechat-ingester/internal/lifedrive"
	"wechat-ingester/internal/line"
	"wechat-ingester/internal/media"
	"wechat-ingester/internal/pipeline"
	"wechat-ingester/internal/source"
	"wechat-ingester/internal/state"
	"wechat-ingester/internal/transport"
	"wechat-ingester/internal/wechat"
)

func main() {
	if len(os.Args) < 2 {
		if bundledSetup() {
			if err := cmdSetup(nil); err != nil {
				fmt.Fprintln(os.Stderr, "Setup:", err)
				os.Exit(1)
			}
			return
		}
		usage()
		os.Exit(2)
	}
	var err error
	switch os.Args[1] {
	case "setup":
		err = cmdSetup(os.Args[2:])
	case "backup":
		err = cmdProfileBackup(os.Args[2:])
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
	case "hydrate":
		err = cmdHydrate(os.Args[2:])
	case "push":
		err = cmdPush(os.Args[2:])
	case "serve":
		err = cmdServe(os.Args[2:])
	case "enroll":
		err = cmdEnroll(os.Args[2:])
	case "chat-push":
		err = cmdChatPush(os.Args[2:])
	case "line-push":
		err = cmdLinePush(os.Args[2:])
	case "line-chat-push":
		err = cmdLineChatPush(os.Args[2:])
	case "line-decrypt":
		err = cmdLineDecrypt(os.Args[2:])
	case "chat-verify":
		err = cmdChatVerify(os.Args[2:])
	case "chat-send":
		err = cmdChatSend(os.Args[2:])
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

func cmdChatVerify(args []string) error {
	fs := newFlags("chat-verify")
	snapshot := fs.String("snapshot", "", "completed encrypted snapshot directory")
	month := fs.String("month", "", "verify a completed YYYY-MM history checkpoint instead of the whole archive")
	owner := fs.String("owner", "", "account owner")
	stateDir := fs.String("state", filepath.Join(defaultStateDir(), "chat"), "computer archive state")
	passwordFile := fs.String("password-file", "", "chat-backup password file")
	endpoint := fs.String("endpoint", "", "receiver chat-ingest URL")
	tokenFile := fs.String("token-file", "", "private receiver-token file")
	readbackStream := fs.Bool("readback-stream", false, "operator-only encrypted read-back tar on stdin; missing files are fetched from the receiver")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *snapshot == "" || *owner == "" || *passwordFile == "" || *endpoint == "" || *tokenFile == "" {
		return fmt.Errorf("chat-verify: snapshot, owner, password-file, endpoint, token-file are required")
	}
	if *month != "" {
		if *readbackStream {
			return fmt.Errorf("streaming verification requires the complete snapshot")
		}
		phases, e := chatarchive.HistoryPhases(*snapshot)
		if e != nil {
			return e
		}
		found := false
		for _, phase := range phases {
			if filepath.Base(phase) == *month {
				*snapshot = phase
				found = true
				break
			}
		}
		if !found {
			return fmt.Errorf("no such history checkpoint")
		}
	}
	b, err := os.ReadFile(filepath.Join(*snapshot, "manifest.json"))
	if err != nil {
		return err
	}
	var manifest chatarchive.Manifest
	if err = json.Unmarshal(b, &manifest); err != nil {
		return err
	}
	pw, err := os.ReadFile(*passwordFile)
	if err != nil {
		return err
	}
	accountState := filepath.Join(*stateDir, chatarchive.AccountFolder(manifest.App, *owner))
	if manifest.Account != chatarchive.AccountFolder(manifest.App, *owner) {
		return fmt.Errorf("snapshot belongs to a different account")
	}
	if _, err = os.Stat(filepath.Join(accountState, "key.json")); err != nil {
		return err
	}
	key, _, err := chatarchive.LoadOrCreateKey(filepath.Join(accountState, "key.json"), strings.TrimRight(strings.SplitN(string(pw), "\n", 2)[0], "\r"))
	if err != nil {
		return err
	}
	mediaArchive, err := chatarchive.OpenMediaArchive(filepath.Join(accountState, "attachments"), key)
	if err != nil {
		return err
	}
	defer mediaArchive.Close()
	token, err := os.ReadFile(*tokenFile)
	if err != nil {
		return err
	}
	var reader *tar.Reader
	var pending *tar.Header
	streamEnded := false
	if *readbackStream {
		reader = tar.NewReader(os.Stdin)
	}
	verified, err := mediaArchive.Verify(*snapshot, &manifest, func(file string, size int64) ([]byte, error) {
		if reader != nil {
			if pending == nil && !streamEnded {
				pending, err = reader.Next()
				if err == io.EOF {
					streamEnded = true
					pending = nil
				} else if err != nil {
					return nil, err
				}
			}
			if pending != nil && pending.Name == file {
				if pending.Typeflag != tar.TypeReg || pending.Size != size {
					return nil, fmt.Errorf("node stream size/type mismatch for %s", file)
				}
				data, e := io.ReadAll(io.LimitReader(reader, size+1))
				if e != nil {
					return nil, e
				}
				pending = nil
				if int64(len(data)) != size {
					return nil, fmt.Errorf("incomplete node stream for %s", file)
				}
				return data, nil
			}
		}
		data, e := transport.FetchCiphertext(*endpoint, strings.TrimSpace(string(token)), manifest.App, manifest.Account, file, size)
		if e != nil {
			return nil, fmt.Errorf("read-back %s: %w", file, e)
		}
		return data, nil
	})
	if err != nil {
		return err
	}
	if reader != nil {
		if pending != nil {
			return fmt.Errorf("unexpected or out-of-order file in node read-back stream")
		}
		if _, e := reader.Next(); e != io.EOF {
			return fmt.Errorf("unexpected trailing data in node read-back stream")
		}
	}
	fmt.Printf("read back and SHA-256 verified %d attachments (%d bytes) from %d encrypted packs\n", verified.Attachments, verified.Bytes, verified.Packs)
	return nil
}

func usage() {
	fmt.Fprint(os.Stderr, `wechat-ingester — local WeChat chat archiver

usage:
  wechat-ingester setup       (guided Mac installation and independent backup profiles)
  wechat-ingester backup      --profile NAME [--scheduled]
  wechat-ingester scan        [-container DIR] [-account WXID]
  wechat-ingester ingest      [-container DIR] [-account WXID] [-archive DIR] [-state DIR] [-batch N] [-chatlog BIN]
  wechat-ingester status      [-archive DIR] [-state DIR] [-account WXID]
  wechat-ingester inspect     -key HEX [-container DIR] [-account WXID]
  wechat-ingester decrypt     -keys config.json -db PATH -out PATH
  wechat-ingester wxgf        -in FILE(.wxgf|.dat) -out OUT.jpg [-ffmpeg BIN] [-aeskey K -xor HEX]
  wechat-ingester hydrate     -msgdir DIR [-top N] [-all]
  wechat-ingester push        -keys config.json -dbdir DIR -msgdir DIR -owner WXID -endpoint URL -token T [-imageaes K -imagexor N] [-suffix HASH] [-out bundle.tgz]
  wechat-ingester serve       -token T -archive DIR [-addr 127.0.0.1:8787] [-leither BIN -node ID] [-ffmpeg BIN] [-tmp DIR] [-maxbytes N] [-dryrun] [-device device.json]
  wechat-ingester enroll      -invitation FILE -device device.json [-label NAME] [-identity http://127.0.0.1:4811]   (node)
  wechat-ingester chat-push   -keys config.json -dbdir DIR -owner WXID -password-file FILE [-endpoint URL -token T] [-state DIR] [-out DIR] [-image-key-file FILE] [-force]   (computer)
  wechat-ingester chat-send   -snapshot DIR -endpoint URL -token-file FILE   (resume an encrypted upload)
  wechat-ingester chat-verify -snapshot DIR -owner WXID -password-file FILE -state DIR -endpoint URL -token-file FILE   (read back and verify all attachments)
  wechat-ingester deobfuscate SRC(.dat|dir) OUTDIR

chat-push extracts and encrypts the chats on this computer with your chat-backup
password and sends only the encrypted archive; serve -device then stores it in
your LePan backup area, where the apps show it under Synced → WeChat.

The key is the account's raw SQLCipher key as 64 hex chars (see README: the
chatlog/wxkey key step). Extraction runs locally; only push/serve use the
network (the node transport), and the LePan backend talks to the local Leither.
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
	keysPath := fs.String("keys", "", "saved salt-to-key map (keeps key material off command arguments)")
	dbPath := fs.String("db", "", "encrypted .db to decrypt")
	out := fs.String("out", "", "output plaintext .db path")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *dbPath == "" || *out == "" {
		return fmt.Errorf("decrypt: -db and -out are required")
	}
	var k []byte
	var err error
	if *keysPath != "" {
		keys, e := wechat.LoadKeyMap(*keysPath)
		if e != nil {
			return e
		}
		f, e := os.Open(*dbPath)
		if e != nil {
			return e
		}
		salt := make([]byte, 16)
		n, e := f.Read(salt)
		f.Close()
		if e != nil || n != 16 {
			return fmt.Errorf("decrypt: cannot read database salt")
		}
		k = keys[hex.EncodeToString(salt)]
		if len(k) != 32 {
			return fmt.Errorf("decrypt: no saved key for this database")
		}
	} else {
		k, err = parseKey(*keyHex)
		if err != nil {
			return err
		}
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

func cmdHydrate(args []string) error {
	fs := newFlags("hydrate")
	msgdir := fs.String("msgdir", "", "msg/ directory")
	top := fs.Int("top", 20, "show at most this many conversations")
	all := fs.Bool("all", false, "list every conversation, not just those needing hydration")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *msgdir == "" {
		return fmt.Errorf("hydrate: -msgdir is required")
	}
	rep := wechat.HydrationReport(*msgdir)
	var needConv, needImgs, haveImgs int
	for _, c := range rep {
		haveImgs += c.FullImages
		if c.NeedsHydrate() {
			needConv++
			needImgs += c.ThumbOnly
		}
	}
	fmt.Printf("hydration: %d conversations, %d full-size images on disk, %d thumbnail-only images in %d conversations need hydrating\n",
		len(rep), haveImgs, needImgs, needConv)
	fmt.Printf("%-34s %8s %10s %6s\n", "conversation", "full", "need", "other")
	shown := 0
	for _, c := range rep {
		if !*all && !c.NeedsHydrate() {
			continue
		}
		if shown >= *top {
			fmt.Printf("… (%d more; raise -top or pass -all)\n", len(rep)-shown)
			break
		}
		fmt.Printf("%-34s %8d %10d %6d\n", c.Suffix, c.FullImages, c.ThumbOnly, c.OtherMedia)
		shown++
	}
	if needConv > 0 {
		fmt.Printf("\nTo hydrate: open each flagged chat in WeChat desktop and let it load the\nimages (scripts/hydrate-wechat.applescript on macOS), then re-run `extract`.\n")
	}
	return nil
}

func cmdPush(args []string) error {
	fs := newFlags("push")
	keysPath := fs.String("keys", "", "wxkey config.json (salt->key map)")
	dbdir := fs.String("dbdir", "", "db_storage directory")
	msgdir := fs.String("msgdir", "", "msg/ directory")
	owner := fs.String("owner", "", "account wxid")
	imageAES := fs.String("imageaes", "", "16-char image AES key")
	imageXor := fs.Int("imagexor", -1, "image XOR byte 0-255")
	endpoint := fs.String("endpoint", "", "node ingest URL, e.g. https://<subdomain>/ingest")
	token := fs.String("token", "", "shared ingest token")
	suffix := fs.String("suffix", "", "bundle only this one conversation's media (DBs still included; good for a first test)")
	out := fs.String("out", "", "also write the bundle to this file")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *dbdir == "" || *msgdir == "" {
		return fmt.Errorf("push: -dbdir and -msgdir are required")
	}
	if *endpoint == "" && *out == "" {
		return fmt.Errorf("push: give -endpoint (to send) and/or -out (to save the bundle)")
	}
	meta := transport.Meta{Version: transport.BundleVersion, Owner: *owner, ImageAES: *imageAES, ImageXOR: *imageXor, Created: time.Now()}

	// Build the bundle to a temp file (so it can be both saved and streamed).
	bundlePath := *out
	if bundlePath == "" {
		tf, err := os.CreateTemp("", "wci-bundle-*.tgz")
		if err != nil {
			return err
		}
		bundlePath = tf.Name()
		tf.Close()
		defer os.Remove(bundlePath)
	}
	bf, err := os.Create(bundlePath)
	if err != nil {
		return err
	}
	if err := transport.WriteBundle(bf, *dbdir, *msgdir, *keysPath, meta, *suffix); err != nil {
		bf.Close()
		return err
	}
	bf.Close()
	if st, err := os.Stat(bundlePath); err == nil {
		fmt.Printf("bundle: %s (%.1f MiB)\n", bundlePath, float64(st.Size())/(1<<20))
	}
	if *endpoint == "" {
		return nil
	}
	if *token == "" {
		return fmt.Errorf("push: -token is required to send to -endpoint")
	}
	res, err := transport.Push(*endpoint, *token, bundlePath)
	if err != nil {
		return err
	}
	if !res.OK {
		return fmt.Errorf("node ingest failed: %s", res.Error)
	}
	fmt.Printf("ingested on node: %d conversations, %d messages; media %d stored (%d wxgf)\n",
		res.Conversations, res.Messages, res.MediaStored, res.MediaWxgf)
	return nil
}

func cmdServe(args []string) error {
	fs := newFlags("serve")
	addr := fs.String("addr", "127.0.0.1:8787", "listen address (TLS terminated by the tunnel in front)")
	token := fs.String("token", "", "shared ingest token (required)")
	tokenFile := fs.String("token-file", "", "owner-only file holding the ingest token")
	archiveRoot := fs.String("archive", DefaultConfig().ArchiveRoot, "archive output directory")
	leitherBin := fs.String("leither", "", "path to the Leither binary (enables LePan upload)")
	nodeID := fs.String("node", "", "node id for share links (else getvar hostid)")
	ffmpegBin := fs.String("ffmpeg", "ffmpeg", "ffmpeg binary for wxgf transcode")
	tmp := fs.String("tmp", "", "directory for unpacking bundles (default: OS temp)")
	maxBytes := fs.Int64("maxbytes", 10<<30, "max bundle size in bytes")
	dryrun := fs.Bool("dryrun", false, "accept and unpack bundles but only report file counts (no decrypt)")
	devicePath := fs.String("device", "", "enrolled device file (from enroll); enables /chat-ingest into the backup area")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *token == "" && *tokenFile != "" {
		b, e := os.ReadFile(*tokenFile)
		if e != nil {
			return e
		}
		*token = strings.TrimSpace(string(b))
	}
	if *token == "" {
		return fmt.Errorf("serve: -token is required")
	}
	if *tmp != "" {
		if err := os.MkdirAll(*tmp, 0o700); err != nil {
			return fmt.Errorf("serve: -tmp %q: %w", *tmp, err)
		}
	}
	backend := buildBackend(*leitherBin, *nodeID)

	ingest := func(u *transport.Unpacked) (transport.Result, error) {
		if *dryrun {
			n := countFiles(u.DBDir) + countFiles(u.MsgDir)
			return transport.Result{MediaStored: countFiles(filepath.Join(u.MsgDir, "attach")), Messages: n}, nil
		}
		if u.KeysPath == "" {
			return transport.Result{}, fmt.Errorf("bundle has no keys.json")
		}
		keys, err := wechat.LoadKeyMap(u.KeysPath)
		if err != nil {
			return transport.Result{}, err
		}
		var img wechat.ImageKey
		if u.Meta.ImageAES != "" {
			img.AES = []byte(u.Meta.ImageAES)
		}
		if u.Meta.ImageXOR >= 0 && u.Meta.ImageXOR <= 255 {
			img.XOR = byte(u.Meta.ImageXOR)
		}
		sum, err := wechat.Extract(u.DBDir, u.MsgDir, keys, u.Meta.Owner, *archiveRoot, backend, nil, img, *ffmpegBin)
		if err != nil {
			return transport.Result{}, err
		}
		return transport.Result{
			Conversations: sum.Conversations, Messages: sum.Messages,
			MediaStored: sum.MediaStored, MediaWxgf: sum.MediaWxgf,
		}, nil
	}

	var chat transport.Ingestor
	var lineIngest transport.Ingestor
	var lineControl func() (bool, error)
	var control func() (bool, error)
	var planner transport.Planner
	var fetcher transport.Fetcher
	var deletions func(string, string) (any, error)
	if *devicePath != "" {
		device, err := lifedrive.LoadDevice(*devicePath)
		if err != nil {
			return err
		}
		client := lifedrive.NewClient(device)
		var chatMu sync.Mutex
		deletions = func(app, account string) (any, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			return chatarchive.ReadDeletions(client, app, account)
		}
		// Which files were last uploaded, so unchanged ones are skipped.
		tagsPath := strings.TrimSuffix(*devicePath, ".json") + ".uploaded.json"
		planner = func(data []byte) ([]string, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			var manifest chatarchive.Manifest
			if err := json.Unmarshal(data, &manifest); err != nil {
				return nil, err
			}
			return chatarchive.Plan(client, &manifest, tagsPath)
		}
		fetcher = func(app, account, file string) ([]byte, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			return chatarchive.ReadCiphertext(client, app, account, file)
		}
		chat = func(u *transport.Unpacked) (transport.Result, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			dir := filepath.Join(u.Dir, transport.ChatRoot)
			m, err := chatarchive.ReadManifest(dir)
			if err != nil {
				return transport.Result{}, err
			}
			up, err := chatarchive.Upload(client, dir, m, tagsPath)
			if err != nil {
				return transport.Result{}, err
			}
			// Record the last backup so a phone shows it before unlocking.
			if !m.Partial {
				if serr := chatarchive.WriteStatus(client, m.App, chatarchive.Status{
					Computer: m.Computer, Account: m.Account,
					Conversations: m.Conversations, Messages: m.Messages,
				}); serr != nil {
					fmt.Fprintf(os.Stderr, "warning: chat status not updated: %v\n", serr)
				}
			}
			return transport.Result{Conversations: m.Conversations, Messages: m.Messages, Uploaded: up.Uploaded, Unchanged: up.Unchanged}, nil
		}
		// The phone's switch is read from the backup area; the computer's
		// hourly agent asks before it does any work. WeChat is the only chat
		// app whose capture tool exists today.
		control = func() (bool, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			ctrl, _, err := chatarchive.ReadControl(client, "WeChat")
			return ctrl.Backup, err
		}
		// LINE media bucket (/line-ingest): plaintext photos/videos written
		// straight into a "LINE Media" folder under the device's backup area,
		// preserving the sender's month/name layout from the bundle. Unlike the
		// encrypted chat path this stores directly viewable files.
		lineIngest = func(u *transport.Unpacked) (transport.Result, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			// Learn the owner's content generation, which every backup write
			// must carry (the chat path opens the client the same way).
			if err := client.Open(); err != nil {
				return transport.Result{}, err
			}
			base := filepath.Join(u.Dir, transport.ChatRoot)
			dest := strings.TrimRight(device.SyncRoot, "/") + "/LINE Media"
			var n int
			var computer string
			walkErr := filepath.WalkDir(base, func(p string, d os.DirEntry, err error) error {
				if err != nil {
					return err
				}
				if d.IsDir() || !d.Type().IsRegular() {
					return nil
				}
				rel, err := filepath.Rel(base, p)
				if err != nil {
					return err
				}
				data, err := os.ReadFile(p)
				if err != nil {
					return err
				}
				// The computer's name travels as a sidecar, not media.
				if rel == "_computer" {
					computer = strings.TrimSpace(string(data))
					return nil
				}
				if err := chatarchive.PutBackupFile(client, dest+"/"+filepath.ToSlash(rel), data); err != nil {
					return fmt.Errorf("line media %s: %w", rel, err)
				}
				n++
				return nil
			})
			if walkErr != nil {
				return transport.Result{}, walkErr
			}
			if n > 0 {
				if err := chatarchive.CommitBackups(client); err != nil {
					return transport.Result{}, err
				}
			}
			// Record the last backup so a phone shows LINE as backed up on every
			// device (WriteStatus commits on its own).
			if err := chatarchive.WriteStatus(client, "LINE", chatarchive.Status{
				LastBackup: time.Now().Format(time.RFC3339), Computer: computer, Messages: n,
			}); err != nil {
				return transport.Result{}, err
			}
			return transport.Result{MediaStored: n}, nil
		}
		// LINE's on/off intent, opt-in: no control.json means off until the
		// phone enables "Back up LINE" in Synced.
		lineControl = func() (bool, error) {
			chatMu.Lock()
			defer chatMu.Unlock()
			ctrl, found, err := chatarchive.ReadControl(client, "LINE")
			if err != nil {
				return false, err
			}
			if !found {
				return false, nil
			}
			return ctrl.Backup, nil
		}
		fmt.Printf("chat archives → backup area %s (device %s)\n", device.SyncRoot, device.Label)
	}

	fmt.Printf("wechat-ingester serve on %s → archive %s (dryrun=%v, upload=%v)\n",
		*addr, *archiveRoot, *dryrun, *leitherBin != "")
	return transport.Serve(*addr, *token, *tmp, *maxBytes, ingest, chat, control, transport.Hooks{Plan: planner, Fetch: fetcher, Deletions: deletions, Line: lineIngest, LineControl: lineControl})
}

func cmdEnroll(args []string) error {
	fs := newFlags("enroll")
	invitation := fs.String("invitation", "", "device invitation JSON from your phone (My devices)")
	devicePath := fs.String("device", "", "where to save the enrolled device (keep private)")
	label := fs.String("label", "WeChat backup", "device name shown in My devices; also its backup folder")
	identity := fs.String("identity", "http://127.0.0.1:4811", "the node's LifeDrive identity service")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *invitation == "" || *devicePath == "" {
		return fmt.Errorf("enroll: -invitation and -device are required")
	}
	inv, err := os.ReadFile(*invitation)
	if err != nil {
		return err
	}
	d, err := lifedrive.Enroll(*identity, inv, *label, func(d *lifedrive.Device) error { return d.Save(*devicePath) }, func(code string) {
		fmt.Printf("Approve %q in LePan → Settings → My devices. Verification code: %s\nWaiting…\n", *label, code)
	})
	if err != nil {
		return err
	}
	if err := d.Save(*devicePath); err != nil {
		return err
	}
	fmt.Printf("enrolled: %s, backup folder %s (saved %s)\n", d.Label, d.SyncRoot, *devicePath)
	return nil
}

func cmdChatPush(args []string) error {
	fs := newFlags("chat-push")
	keysPath := fs.String("keys", "", "wxkey config.json (salt->key map)")
	dbdir := fs.String("dbdir", "", "db_storage directory")
	owner := fs.String("owner", "", "account wxid (without the folder suffix)")
	passwordFile := fs.String("password-file", "", "file holding the chat-backup password (first line)")
	imageKeyFile := fs.String("image-key-file", "", "private JSON with the separately acquired image key and XOR key")
	stateDir := fs.String("state", filepath.Join(defaultStateDir(), "chat"), "where this computer keeps each archive's key.json")
	endpoint := fs.String("endpoint", "", "node chat ingest URL, e.g. http://127.0.0.1:18787/chat-ingest")
	token := fs.String("token", "", "shared ingest token")
	tokenFile := fs.String("token-file", "", "private file holding the shared ingest token")
	out := fs.String("out", "", "keep the encrypted archive in this directory (default: temporary)")
	force := fs.Bool("force", false, "back up even if the phone's switch is off")
	scheduled := fs.Bool("scheduled", false, "poll the switch; capture on enable and at most hourly while enabled")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *keysPath == "" || *dbdir == "" || *owner == "" || *passwordFile == "" {
		return fmt.Errorf("chat-push: -keys, -dbdir, -owner and -password-file are required")
	}
	if *tokenFile != "" {
		b, e := os.ReadFile(*tokenFile)
		if e != nil {
			return e
		}
		*token = strings.TrimSpace(string(b))
	}
	accountState := filepath.Join(*stateDir, chatarchive.AccountFolder("WeChat", *owner))
	var schedule struct {
		Enabled   bool  `json:"enabled"`
		Completed int64 `json:"completed"`
		Attempted int64 `json:"attempted,omitempty"`
	}
	schedulePath := filepath.Join(accountState, "schedule.json")
	if *scheduled {
		if *endpoint == "" {
			return fmt.Errorf("scheduled capture needs an endpoint")
		}
		if b, e := os.ReadFile(schedulePath); e == nil {
			if e = json.Unmarshal(b, &schedule); e != nil {
				return e
			}
		} else if !os.IsNotExist(e) {
			return e
		}
	}
	saveSchedule := func(enabled bool, completed int64) error {
		if !*scheduled {
			return nil
		}
		schedule.Enabled, schedule.Completed = enabled, completed
		b, e := json.Marshal(schedule)
		if e != nil {
			return e
		}
		if e = os.MkdirAll(accountState, 0700); e != nil {
			return e
		}
		return os.WriteFile(schedulePath, b, 0600)
	}
	// Honor the phone's "Back up WeChat" switch before doing any work. The
	// hourly agent runs this unconditionally; the switch lives on the node.
	if *endpoint != "" && !*force {
		if *token == "" {
			return fmt.Errorf("chat-push: -token is required to check the backup switch")
		}
		ctrl, err := transport.GetControl(*endpoint, *token)
		if err != nil {
			return fmt.Errorf("chat-push: could not read the backup switch: %w", err)
		}
		if !ctrl.Backup {
			fmt.Println("Back up WeChat is off; nothing to do.")
			return saveSchedule(false, schedule.Completed)
		}
		if *scheduled && schedule.Enabled && time.Now().Unix()-schedule.Completed < 3600 {
			fmt.Println("Back up WeChat is on; waiting for the next hourly capture.")
			return nil
		}
		// A failed capture must not rerun the full extraction every minute.
		// Retry it after a pause; an off-then-on switch still captures at once.
		if *scheduled && schedule.Enabled && time.Now().Unix()-schedule.Attempted < 600 {
			fmt.Println("Back up WeChat is on; the last capture failed, retrying in a few minutes.")
			return nil
		}
		if *scheduled {
			schedule.Attempted = time.Now().Unix()
			if err := saveSchedule(true, schedule.Completed); err != nil {
				return err
			}
		}
	}
	deletionPolicy := chatarchive.Deletions{}
	if *endpoint != "" {
		var err error
		deletionPolicy, err = chatarchive.FetchDeletions(*endpoint, *token, "WeChat", chatarchive.AccountFolder("WeChat", *owner))
		if err != nil {
			return err
		}
	}
	pw, err := os.ReadFile(*passwordFile)
	if err != nil {
		return err
	}
	password := strings.TrimRight(strings.SplitN(string(pw), "\n", 2)[0], "\r")
	keys, err := wechat.LoadKeyMap(*keysPath)
	if err != nil {
		return err
	}
	work, err := os.MkdirTemp("", "wci-chat-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)
	const app = "WeChat"
	key, keyFile, err := chatarchive.LoadOrCreateKey(filepath.Join(accountState, "key.json"), password)
	if err != nil {
		return err
	}
	var imageKey wechat.ImageKey
	if *imageKeyFile == "" {
		candidate := filepath.Join(accountState, "image-key.json")
		if _, e := os.Stat(candidate); e == nil {
			*imageKeyFile = candidate
		} else if !os.IsNotExist(e) {
			return e
		}
	}
	if *imageKeyFile != "" {
		imageKey, err = wechat.LoadImageKey(*imageKeyFile)
		if err != nil {
			return err
		}
	}
	mediaArchive, err := chatarchive.OpenMediaArchive(filepath.Join(accountState, "attachments"), key)
	if err != nil {
		return err
	}
	defer mediaArchive.Close()
	mediaArchive.DeletionCutoffs = deletionPolicy.Cutoffs
	fmt.Println("capturing local attachments and voice data; originals stay encrypted in the backup")
	sum, err := wechat.Extract(*dbdir, "", keys, *owner, filepath.Join(work, "plain"), buildBackend("", ""), nil, imageKey, "ffmpeg", mediaArchive)
	if err != nil {
		return err
	}
	if err = chatarchive.ApplyCutoffs(filepath.Join(work, "plain"), deletionPolicy); err != nil {
		return err
	}
	dir := *out
	if dir == "" {
		dir = filepath.Join(work, "encrypted")
	}
	computer, _ := os.Hostname()
	m, err := chatarchive.Build(filepath.Join(work, "plain"), dir, app, *owner, computer, key, keyFile, sum.AvatarIndex)
	if err != nil {
		return err
	}
	m.DeletionRevision, m.DeletionCutoffs = deletionPolicy.Revision, deletionPolicy.Cutoffs
	if err = mediaArchive.Stage(dir, m); err != nil {
		return err
	}
	if err = chatarchive.BuildHistory(dir, m, key); err != nil {
		return err
	}
	m.Delta = *endpoint != ""
	manifestJSON, err := json.MarshalIndent(m, "", " ")
	if err != nil {
		return err
	}
	if err = os.WriteFile(filepath.Join(dir, "manifest.json"), manifestJSON, 0600); err != nil {
		return err
	}
	fmt.Printf("encrypted %d conversations, %d messages into %d files (extracted %d)\n", m.Conversations, m.Messages, len(m.Files), sum.Messages)
	fmt.Printf("included %d locally cached owner/contact/group/sender avatars\n", sum.Avatars)
	fmt.Printf("preserved %d attachments (%d bytes); %d media messages have no resolved local attachment\n", m.Attachments, m.AttachmentBytes, sum.MissingAttachments)
	released := 0
	for _, f := range m.Files {
		if f.Released {
			released++
		}
	}
	if *endpoint == "" {
		if released > 0 {
			fmt.Printf("%d attachment packs are only on the node and are not in this snapshot\n", released)
		}
		return nil
	}
	if *token == "" {
		return fmt.Errorf("chat-push: -token is required to send to -endpoint")
	}
	check := func() error {
		if *force {
			return nil
		}
		control, e := transport.GetControl(*endpoint, *token)
		if e != nil {
			return e
		}
		if !control.Backup {
			return fmt.Errorf("Back up WeChat is off; upload paused and can resume")
		}
		return nil
	}
	if err = sendChatSnapshot(dir, m, *endpoint, *token, filepath.Join(work, "chat.tgz"), check); err != nil {
		return err
	}
	// The node has now committed every file of this snapshot.
	freed, err := mediaArchive.ReleaseStored(m)
	if err != nil {
		return err
	}
	if freed > 0 {
		fmt.Printf("removed local copies of attachment packs stored on the node: %d bytes\n", freed)
	}
	return saveSchedule(true, time.Now().Unix())
}

// cmdLinePush scans LINE for Mac's media cache and ships the media that is new
// since the last run to the node's /line-ingest endpoint, which writes it into
// the owner's backup area ("LINE Media"). It reuses the same enrolled-device
// serve transport as chat-push; only the node-side write differs (plaintext
// files, not encrypted chat packs). Run it often: that is what keeps media
// ahead of LINE's ~1-2 week server-side expiry.
func cmdLinePush(args []string) error {
	fs := newFlags("line-push")
	cache := fs.String("cache", "", "LINE media cache root (default: auto-locate the macOS group container)")
	stateDir := fs.String("state", filepath.Join(defaultStateDir(), "line"), "where this computer records what it has pushed")
	endpoint := fs.String("endpoint", "", "node line ingest URL, e.g. http://127.0.0.1:18787/line-ingest")
	token := fs.String("token", "", "shared ingest token")
	tokenFile := fs.String("token-file", "", "private file holding the shared ingest token")
	minBytes := fs.Int64("min-bytes", 16384, "ignore files smaller than this (filters stickers/emoji/UI art)")
	out := fs.String("out", "", "also keep a local copy of pushed media under here")
	limit := fs.Int("limit", 0, "cap the number of files sent this run (0 = no cap); oldest first")
	dryRun := fs.Bool("dry-run", false, "scan and report what would be sent; send nothing")
	force := fs.Bool("force", false, "push even if the phone's Back up LINE switch is off")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *tokenFile != "" {
		b, e := os.ReadFile(*tokenFile)
		if e != nil {
			return e
		}
		*token = strings.TrimSpace(string(b))
	}
	if *cache == "" {
		*cache = line.DefaultCacheRoot()
	}
	if *cache == "" {
		return fmt.Errorf("line-push: could not locate the LINE media cache; pass -cache")
	}
	if fi, err := os.Stat(*cache); err != nil || !fi.IsDir() {
		return fmt.Errorf("line-push: LINE media cache not found at %q: %w", *cache, err)
	}
	statePath := filepath.Join(*stateDir, "push-state.json")
	st, err := line.LoadState(statePath)
	if err != nil {
		return err
	}
	res, err := line.Scan(*cache, st, *minBytes)
	if err != nil {
		return err
	}
	// Oldest first, so a capped first run backfills chronologically.
	sort.Slice(res.New, func(i, j int) bool { return res.New[i].MTime.Before(res.New[j].MTime) })
	send := res.New
	if *limit > 0 && len(send) > *limit {
		send = send[:*limit]
	}
	var bytes int64
	for _, m := range send {
		bytes += m.Size
	}
	tag := ""
	if *dryRun {
		tag = " (dry run)"
	}
	fmt.Printf("LINE media push%s\n  cache: %s\n", tag, *cache)
	fmt.Printf("  scanned %d, candidates %d; new to send: %d of %d (%.1f MiB)\n",
		res.Scanned, res.Candidate, len(send), len(res.New), float64(bytes)/(1<<20))
	if res.Errors > 0 {
		fmt.Printf("  WARNING: %d cache entries were unreadable — likely macOS privacy (TCC).\n", res.Errors)
		fmt.Printf("           Grant Full Disk Access to the program running this, then retry.\n")
	}
	if *dryRun {
		if len(send) == 0 {
			fmt.Println("  nothing new to send.")
		}
		return nil
	}
	if *endpoint == "" || *token == "" {
		if len(send) == 0 {
			fmt.Println("  nothing new to send.")
			return nil
		}
		return fmt.Errorf("line-push: -endpoint and -token are required to send")
	}
	// Honor the phone's "Back up LINE" switch before sending anything.
	if !*force {
		ctrl, err := transport.GetLineControl(*endpoint, *token)
		if err != nil {
			return fmt.Errorf("line-push: could not read the backup switch: %w", err)
		}
		if !ctrl.Backup {
			fmt.Println("  Back up LINE is off; nothing sent.")
			return nil
		}
	}

	// Stage the selected media into a temp tree in the archive layout, then
	// bundle and push it. The staging dir is a sibling of the bundle so the
	// bundle never contains itself.
	work, err := os.MkdirTemp("", "wci-line-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)
	stage := filepath.Join(work, "media")
	// Ensure the staging dir exists even with no new media, so a status-only
	// run (the _computer sidecar alone) still bundles and refreshes the node.
	if err := os.MkdirAll(stage, 0o755); err != nil {
		return err
	}
	for _, m := range send {
		rel := m.RelPath()
		if err := line.CopyInto(filepath.Join(stage, rel), m.SrcPath, m.MTime); err != nil {
			return err
		}
		if *out != "" {
			if err := line.CopyInto(filepath.Join(*out, rel), m.SrcPath, m.MTime); err != nil {
				return err
			}
		}
	}
	// The computer's name travels beside the media so the node's status.json
	// can show which computer backed up.
	if host, _ := os.Hostname(); host != "" {
		if err := os.WriteFile(filepath.Join(stage, "_computer"), []byte(host), 0o600); err != nil {
			return err
		}
	}
	bundlePath := filepath.Join(work, "line-bundle.tgz")
	bf, err := os.Create(bundlePath)
	if err != nil {
		return err
	}
	if err := transport.WriteDirBundle(bf, stage); err != nil {
		bf.Close()
		return err
	}
	bf.Close()

	pushed, err := transport.Push(*endpoint, *token, bundlePath)
	if err != nil {
		return err
	}
	if !pushed.OK {
		return fmt.Errorf("node line ingest failed: %s", pushed.Error)
	}
	if len(send) == 0 {
		fmt.Println("  no new media; refreshed the backup status on the node.")
		return nil
	}
	// Record what the node accepted so re-runs skip it.
	now := time.Now().UTC().Format(time.RFC3339)
	for _, m := range send {
		st.Archived[m.Hash] = line.ArchiveRec{Path: "LINE Media/" + m.RelPath(), Bytes: m.Size, Type: m.Type, First: now}
	}
	if err := st.Save(statePath); err != nil {
		return err
	}
	fmt.Printf("  pushed %d files; node stored %d; archive now tracks %d media.\n", len(send), pushed.MediaStored, len(st.Archived))
	return nil
}

// cmdLineDecrypt decrypts LINE's files out of an encrypted iOS backup into a
// plain output directory. It runs in the FDA-granted wci binary so a scheduled
// run can read the TCC-protected MobileSync backup without Full Disk Access on
// python. The decrypted output is then read by line-chat-push (no FDA needed).
func cmdLineDecrypt(args []string) error {
	fs := newFlags("line-decrypt")
	backup := fs.String("backup", "", "iOS backup directory (…/MobileSync/Backup/<udid>)")
	passwordFile := fs.String("password-file", "", "file holding the iPhone backup-encryption password")
	out := fs.String("out", "", "directory to write the decrypted LINE DBs and thumbs into")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *backup == "" || *passwordFile == "" || *out == "" {
		return fmt.Errorf("line-decrypt: -backup, -password-file and -out are required")
	}
	if err := os.MkdirAll(*out, 0o755); err != nil {
		return err
	}
	n, err := line.DecryptBackup(*backup, *passwordFile, *out)
	if err != nil {
		return err
	}
	fmt.Printf("LINE files in backup: %d; decrypted LINE DBs + thumbs -> %s\n", n, *out)
	return nil
}

// cmdLineChatPush builds a LINE chat archive from the iOS Line.sqlite and ships
// it through the same encrypted chat-archive pipeline as WeChat (chatarchive.
// Build + /chat-ingest with app="LINE"), so the apps render LINE by chat. This
// is the Tier-2 text pass; media attachment is layered on later.
func cmdLineChatPush(args []string) error {
	fs := newFlags("line-chat-push")
	lineDB := fs.String("db", "", "decrypted iOS Line.sqlite")
	ugDB := fs.String("ug", "", "iOS UnifiedGroup.sqlite for group names (optional)")
	thumbs := fs.String("thumbs", "", "directory of extracted message thumbnails named <ZID>.thumb (optional)")
	metaJSON := fs.String("meta", "", "media metadata JSON from line_media_meta.py (optional)")
	filesDir := fs.String("files", "", "directory of files the user exported from LINE (matched to messages by name and size) to attach real document bytes (optional)")
	owner := fs.String("owner", "line", "stable account id for this LINE account")
	passwordFile := fs.String("password-file", "", "file holding the chat-backup password (first line)")
	stateDir := fs.String("state", filepath.Join(defaultStateDir(), "line-chat"), "where this computer keeps each archive's key.json")
	endpoint := fs.String("endpoint", "", "node chat ingest URL, e.g. http://127.0.0.1:18787/chat-ingest")
	token := fs.String("token", "", "shared ingest token")
	tokenFile := fs.String("token-file", "", "private file holding the shared ingest token")
	out := fs.String("out", "", "keep the encrypted archive in this directory (default: temporary)")
	force := fs.Bool("force", false, "push even when the phone's Back up LINE switch is off")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *lineDB == "" || *passwordFile == "" {
		return fmt.Errorf("line-chat-push: -db and -password-file are required")
	}
	if *tokenFile != "" {
		b, e := os.ReadFile(*tokenFile)
		if e != nil {
			return e
		}
		*token = strings.TrimSpace(string(b))
	}
	// Honor the phone's "Back up LINE" switch before doing any work: no
	// control.json (never turned on) means off, so a scheduled run stays idle
	// until the user enables it. Only gate when actually pushing to a node.
	// The chat archive ships to /chat-ingest, but the LINE on/off intent lives
	// at the sibling /line-control (GetLineControl derives it from /line-ingest).
	if *endpoint != "" && !*force {
		if *token == "" {
			return fmt.Errorf("line-chat-push: -token is required to check the backup switch")
		}
		lineEndpoint := strings.TrimSuffix(*endpoint, "/chat-ingest") + "/line-ingest"
		ctrl, err := transport.GetLineControl(lineEndpoint, *token)
		if err != nil {
			return fmt.Errorf("line-chat-push: could not read the backup switch: %w", err)
		}
		if !ctrl.Backup {
			fmt.Println("Back up LINE is off; nothing to do.")
			return nil
		}
	}
	pw, err := os.ReadFile(*passwordFile)
	if err != nil {
		return err
	}
	password := strings.TrimRight(strings.SplitN(string(pw), "\n", 2)[0], "\r")

	const app = "LINE"
	accountState := filepath.Join(*stateDir, chatarchive.AccountFolder(app, *owner))
	key, keyFile, err := chatarchive.LoadOrCreateKey(filepath.Join(accountState, "key.json"), password)
	if err != nil {
		return err
	}
	work, err := os.MkdirTemp("", "wci-linechat-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)

	mediaArchive, err := chatarchive.OpenMediaArchive(filepath.Join(accountState, "attachments"), key)
	if err != nil {
		return err
	}
	defer mediaArchive.Close()

	plain := filepath.Join(work, "plain")
	conversations, messages, err := line.ExtractChats(*lineDB, *ugDB, *thumbs, *metaJSON, *filesDir, plain, mediaArchive)
	if err != nil {
		return err
	}
	computer, _ := os.Hostname()
	dir := *out
	if dir == "" {
		dir = filepath.Join(work, "encrypted")
	}
	m, err := chatarchive.Build(plain, dir, app, *owner, computer, key, keyFile)
	if err != nil {
		return err
	}
	if err := mediaArchive.Stage(dir, m); err != nil {
		return err
	}
	if err := chatarchive.BuildHistory(dir, m, key); err != nil {
		return err
	}
	m.Delta = *endpoint != ""
	manifestJSON, err := json.MarshalIndent(m, "", " ")
	if err != nil {
		return err
	}
	if err := os.WriteFile(filepath.Join(dir, "manifest.json"), manifestJSON, 0o600); err != nil {
		return err
	}
	fmt.Printf("LINE chat archive: %d conversations, %d messages (extracted %d/%d)\n", m.Conversations, m.Messages, conversations, messages)
	if *endpoint == "" {
		return nil
	}
	if *token == "" {
		return fmt.Errorf("line-chat-push: -token is required to send to -endpoint")
	}
	if err := sendChatSnapshot(dir, m, *endpoint, *token, filepath.Join(work, "chat.tgz")); err != nil {
		return err
	}
	fmt.Println("pushed LINE chat archive to the node.")
	return nil
}

func sendChatSnapshot(dir string, m *chatarchive.Manifest, endpoint, token, bundle string, checks ...func() error) error {
	if err := chatarchive.ValidateManifest(m); err != nil {
		return err
	}
	if m.Partial {
		return fmt.Errorf("chat-send needs a complete snapshot manifest")
	}
	phases, err := chatarchive.HistoryPhases(dir)
	if err != nil {
		return err
	}
	if len(phases) > 0 {
		b, e := json.Marshal(m)
		if e != nil {
			return e
		}
		needed, e := transport.PlanBundle(endpoint, token, b)
		if e != nil {
			return e
		}
		firstBackup := false
		remaining := map[string]bool{}
		for _, name := range needed {
			remaining[name] = true
			if name == "key.json" {
				firstBackup = true
			}
		}
		if len(needed) > 0 {
			for _, phase := range phases {
				checkpoint, e := chatarchive.ReadManifest(phase)
				if e != nil {
					return e
				}
				if checkpoint.App != m.App || checkpoint.Account != m.Account {
					return fmt.Errorf("history checkpoint belongs to a different archive")
				}
				changed := false
				for _, f := range checkpoint.Files {
					if f.Path != "index.json.enc" && remaining[f.Path] {
						changed = true
						break
					}
				}
				if !changed {
					continue
				}
				// Preserve older months already visible on an existing archive.
				if !firstBackup {
					checkpoint.Partial = true
					var files []chatarchive.File
					for _, f := range checkpoint.Files {
						if f.Path != "index.json.enc" {
							files = append(files, f)
						}
					}
					checkpoint.Files = files
				}
				fmt.Printf("syncing chat history: %s (newest first)\n", filepath.Base(phase))
				if e = sendChatSnapshotStage(phase, checkpoint, endpoint, token, bundle, checks...); e != nil {
					return e
				}
				for _, f := range checkpoint.Files {
					if f.Path != "index.json.enc" {
						delete(remaining, f.Path)
					}
				}
			}
		}
	}
	return sendChatSnapshotStage(dir, m, endpoint, token, bundle, checks...)
}

func sendChatSnapshotStage(dir string, m *chatarchive.Manifest, endpoint, token, bundle string, checks ...func() error) error {
	if err := chatarchive.ValidateManifest(m); err != nil {
		return err
	}
	wire := *m
	wire.Delta = true
	m = &wire
	manifestJSON, err := json.Marshal(m)
	if err != nil {
		return err
	}
	needed, err := transport.PlanBundle(endpoint, token, manifestJSON)
	if err != nil {
		return err
	}
	allowed := map[string]bool{}
	for _, file := range m.Files {
		allowed[file.Path] = true
	}
	seen := map[string]bool{}
	for _, name := range needed {
		if !allowed[name] || seen[name] {
			return fmt.Errorf("receiver requested an unexpected or duplicate file")
		}
		if _, e := os.Stat(filepath.Join(dir, filepath.FromSlash(name))); os.IsNotExist(e) {
			return fmt.Errorf("the node no longer has %s, and this computer removed its copy after the node stored it; nothing was sent", name)
		}
		seen[name] = true
	}
	fmt.Printf("receiver needs %d files; %d unchanged files will not be retransmitted\n", len(needed), len(m.Files)-len(needed))

	byPath := map[string]chatarchive.File{}
	for _, file := range m.Files {
		byPath[file.Path] = file
	}
	send := func(manifest *chatarchive.Manifest, files []string) error {
		for _, check := range checks {
			if e := check(); e != nil {
				return e
			}
		}
		b, e := json.Marshal(manifest)
		if e != nil {
			return e
		}
		f, e := os.Create(bundle)
		if e != nil {
			return e
		}
		e = transport.WriteSelectedChatBundle(f, dir, files, b)
		closeErr := f.Close()
		if e != nil {
			return e
		}
		if closeErr != nil {
			return closeErr
		}
		result, e := transport.Push(endpoint, token, bundle)
		if e != nil {
			return e
		}
		if !result.OK {
			return fmt.Errorf("node chat ingest failed: %s", result.Error)
		}
		fmt.Printf("stored in backup area: %d files uploaded, %d unchanged\n", result.Uploaded, result.Unchanged)
		return nil
	}
	var packs, metadata []string
	for _, name := range needed {
		if strings.HasPrefix(name, "media/") {
			packs = append(packs, name)
		} else {
			metadata = append(metadata, name)
		}
	}
	// Publish and commit bounded pack batches first. The final snapshot then
	// checks every referenced pack before publishing any new conversation index.
	for start := 0; start < len(packs); start += 32 {
		batch := packs[start:min(start+32, len(packs))]
		partial := *m
		partial.Partial = true
		partial.Files = nil
		partial.Attachments = 0
		partial.AttachmentBytes = 0
		for _, name := range batch {
			partial.Files = append(partial.Files, byPath[name])
		}
		if err = send(&partial, batch); err != nil {
			return err
		}
		fmt.Printf("attachment packs stored on node: %d of %d\n", start+len(batch), len(packs))
	}
	if err = send(m, metadata); err != nil {
		return err
	}
	return nil
}

func cmdChatSend(args []string) error {
	fs := newFlags("chat-send")
	snapshot := fs.String("snapshot", "", "encrypted snapshot directory")
	endpoint := fs.String("endpoint", "", "node receiver endpoint")
	tokenFile := fs.String("token-file", "", "private receiver-token file")
	if err := fs.Parse(args); err != nil {
		return err
	}
	if *snapshot == "" || *endpoint == "" || *tokenFile == "" {
		return fmt.Errorf("chat-send: snapshot, endpoint and token-file are required")
	}
	b, err := os.ReadFile(filepath.Join(*snapshot, "manifest.json"))
	if err != nil {
		return err
	}
	var manifest chatarchive.Manifest
	if err = json.Unmarshal(b, &manifest); err != nil {
		return err
	}
	token, err := os.ReadFile(*tokenFile)
	if err != nil {
		return err
	}
	work, err := os.MkdirTemp("", "wci-send-*")
	if err != nil {
		return err
	}
	defer os.RemoveAll(work)
	return sendChatSnapshot(*snapshot, &manifest, *endpoint, strings.TrimSpace(string(token)), filepath.Join(work, "chat.tgz"))
}

func countFiles(dir string) int {
	n := 0
	_ = filepath.Walk(dir, func(_ string, fi os.FileInfo, err error) error {
		if err == nil && fi.Mode().IsRegular() {
			n++
		}
		return nil
	})
	return n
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
