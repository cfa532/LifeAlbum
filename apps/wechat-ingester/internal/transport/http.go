package transport

import (
	"bytes"
	"crypto/subtle"
	"encoding/json"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"os"
	"strings"
	"time"
)

func FetchCiphertext(endpoint, token, app, account, file string, expected int64) ([]byte, error) {
	q := url.Values{"app": {app}, "account": {account}, "file": {file}}
	address := strings.TrimSuffix(strings.TrimRight(endpoint, "/"), "/chat-ingest") + "/chat-fetch?" + q.Encode()
	req, err := http.NewRequest(http.MethodGet, address, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	response, err := (&http.Client{Timeout: 10 * time.Minute}).Do(req)
	if err != nil {
		return nil, err
	}
	defer response.Body.Close()
	if response.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("archive read-back returned HTTP %d", response.StatusCode)
	}
	data, err := io.ReadAll(io.LimitReader(response.Body, expected+1))
	if err != nil {
		return nil, err
	}
	if int64(len(data)) != expected {
		return nil, fmt.Errorf("archive read-back size mismatch: expected %d bytes, received %d", expected, len(data))
	}
	return data, nil
}

// maxPlanBytes bounds a /chat-plan manifest and its reply. Both list every
// archive file (~170 bytes each), so this admits ~390k packs and chat months.
const maxPlanBytes = 64 << 20

// The deadline covers sending the entire manifest over the tunnel, the
// receiver's catalog lookup and the reply. Large archives need the same
// allowance as an archive read, even when very few files have changed.
const planTimeout = 10 * time.Minute

func PlanBundle(endpoint, token string, manifest []byte) ([]string, error) {
	var err error
	for attempt := 0; attempt < 4; attempt++ {
		var needed []string
		needed, err = planBundleOnce(endpoint, token, manifest)
		if err == nil || !strings.Contains(err.Error(), "catalog_cursor_changed") {
			return needed, err
		}
	}
	return nil, err
}

func planBundleOnce(endpoint, token string, manifest []byte) ([]string, error) {
	url := strings.TrimSuffix(strings.TrimRight(endpoint, "/"), "/chat-ingest") + "/chat-plan"
	req, err := http.NewRequest(http.MethodPost, url, bytes.NewReader(manifest))
	if err != nil {
		return nil, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	req.Header.Set("Content-Type", "application/json")
	started := time.Now()
	defer func() {
		if elapsed := time.Since(started); elapsed >= 10*time.Second {
			fmt.Fprintf(os.Stderr, "slow chat plan: %d manifest bytes in %s (including catalog lookup)\n", len(manifest), elapsed.Round(time.Millisecond))
		}
	}()
	resp, err := (&http.Client{Timeout: planTimeout}).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	if resp.StatusCode == http.StatusNotFound {
		return nil, fmt.Errorf("the node WeChat receiver needs an attachment-capable update")
	}
	if resp.StatusCode != http.StatusOK {
		var failure struct {
			Error string `json:"error"`
		}
		if json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&failure) == nil && failure.Error != "" {
			return nil, fmt.Errorf("chat plan returned HTTP %d: %s", resp.StatusCode, failure.Error)
		}
		return nil, fmt.Errorf("chat plan returned HTTP %d", resp.StatusCode)
	}
	var plan struct {
		OK      bool     `json:"ok"`
		Version int      `json:"version"`
		Needed  []string `json:"needed"`
	}
	if err = json.NewDecoder(io.LimitReader(resp.Body, maxPlanBytes)).Decode(&plan); err != nil {
		return nil, err
	}
	if !plan.OK || plan.Version != 1 {
		return nil, fmt.Errorf("unsupported chat plan")
	}
	return plan.Needed, nil
}

// Result is the JSON the node returns after ingesting a bundle.
type Result struct {
	OK            bool `json:"ok"`
	Conversations int  `json:"conversations"`
	Messages      int  `json:"messages"`
	MediaStored   int  `json:"media_stored"`
	MediaWxgf     int  `json:"media_wxgf"`
	// Encrypted chat archive (/chat-ingest): files written to the backup area
	// and files skipped because they had not changed.
	Uploaded  int    `json:"uploaded,omitempty"`
	Unchanged int    `json:"unchanged,omitempty"`
	Error     string `json:"error,omitempty"`
}

// Push streams bundlePath to the node's ingest endpoint with a Bearer token and
// returns the node's Result. The HTTP client has no total timeout because a
// large media tree can take a while to upload and ingest; it relies on TCP
// keepalive and the server's own read timeout.
func Push(endpoint, token, bundlePath string) (*Result, error) {
	f, err := os.Open(bundlePath)
	if err != nil {
		return nil, err
	}
	defer f.Close()
	st, err := f.Stat()
	if err != nil {
		return nil, err
	}
	req, err := http.NewRequest(http.MethodPost, endpoint, f)
	if err != nil {
		return nil, err
	}
	req.ContentLength = st.Size()
	req.Header.Set("Content-Type", "application/gzip")
	req.Header.Set("Authorization", "Bearer "+token)

	resp, err := (&http.Client{}).Do(req)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode != http.StatusOK {
		return nil, fmt.Errorf("ingest endpoint returned %s: %s", resp.Status, strings.TrimSpace(string(body)))
	}
	var r Result
	if err := json.Unmarshal(body, &r); err != nil {
		return nil, fmt.Errorf("ingest endpoint returned non-JSON: %s", strings.TrimSpace(string(body)))
	}
	return &r, nil
}

// GetControl asks the node whether the phone's switch is on. The endpoint is
// the chat-ingest URL; its companion /chat-control is derived from it. A node
// too old to answer (404) is treated as on, so an unchanged node keeps backing
// up as before.
// GetLineControl reads the LINE on/off intent from the node, deriving
// /line-control from the /line-ingest endpoint. A node without the route (404)
// is treated as on, so an older node never silently blocks a push; the opt-in
// default (no control.json = off) is enforced on the node side.
func GetLineControl(lineEndpoint, token string) (Control, error) {
	u := strings.TrimSuffix(lineEndpoint, "/line-ingest") + "/line-control"
	req, err := http.NewRequest(http.MethodGet, u, nil)
	if err != nil {
		return Control{}, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := (&http.Client{Timeout: time.Minute}).Do(req)
	if err != nil {
		return Control{}, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode == http.StatusNotFound {
		return Control{OK: true, Backup: true}, nil
	}
	if resp.StatusCode != http.StatusOK {
		return Control{}, fmt.Errorf("line-control returned %s: %s", resp.Status, strings.TrimSpace(string(body)))
	}
	var c struct {
		OK     bool  `json:"ok"`
		Backup *bool `json:"backup"`
	}
	if err := json.Unmarshal(body, &c); err != nil {
		return Control{}, fmt.Errorf("line-control returned non-JSON: %s", strings.TrimSpace(string(body)))
	}
	if !c.OK || c.Backup == nil {
		return Control{}, fmt.Errorf("line-control returned an invalid control record")
	}
	return Control{OK: true, Backup: *c.Backup}, nil
}

func GetControl(chatEndpoint, token string) (Control, error) {
	u := strings.TrimSuffix(chatEndpoint, "/chat-ingest") + "/chat-control"
	req, err := http.NewRequest(http.MethodGet, u, nil)
	if err != nil {
		return Control{}, err
	}
	req.Header.Set("Authorization", "Bearer "+token)
	resp, err := (&http.Client{Timeout: time.Minute}).Do(req)
	if err != nil {
		return Control{}, err
	}
	defer resp.Body.Close()
	body, _ := io.ReadAll(io.LimitReader(resp.Body, 1<<20))
	if resp.StatusCode == http.StatusNotFound {
		return Control{OK: true, Backup: true}, nil
	}
	if resp.StatusCode != http.StatusOK {
		return Control{}, fmt.Errorf("chat-control returned %s: %s", resp.Status, strings.TrimSpace(string(body)))
	}
	var c struct {
		OK     bool  `json:"ok"`
		Backup *bool `json:"backup"`
	}
	if err := json.Unmarshal(body, &c); err != nil {
		return Control{}, fmt.Errorf("chat-control returned non-JSON: %s", strings.TrimSpace(string(body)))
	}
	if !c.OK || c.Backup == nil {
		return Control{}, fmt.Errorf("chat-control returned an invalid control record")
	}
	return Control{OK: true, Backup: *c.Backup}, nil
}

// Ingestor runs the extractor over an unpacked bundle and returns a Result. It
// is supplied by the node binary so this package stays decoupled from the
// extractor and its toolchain.
type Ingestor func(u *Unpacked) (Result, error)

// Control is the on/off intent the node reports to the computer's chat-push
// agent so it runs only while the phone's switch is on.
type Control struct {
	OK     bool `json:"ok"`
	Backup bool `json:"backup"`
}

// Serve runs the node-side ingest HTTP server. TLS is expected to be terminated
// by Cloudflare (or another reverse proxy) in front, so this listens on plain
// HTTP bound to localhost and the tunnel connects to it. token guards /ingest
// with a constant-time Bearer check. tmpRoot is where bundles are unpacked
// (""=OS temp). maxBytes caps bundle size. chat, when set, serves
// /chat-ingest for encrypted chat archives the same way. control, when set,
// answers GET /chat-ingest's companion /chat-control with the on/off intent.
// Handler can also serve encrypted archives without the legacy raw-database endpoint.
type Planner func([]byte) ([]string, error)
type Fetcher func(string, string, string) ([]byte, error)
type Hooks struct {
	Plan      Planner
	Fetch     Fetcher
	Deletions func(string, string) (any, error)
	// Line, when set, serves /line-ingest: a plaintext media bundle (the LINE
	// media archive) written straight into the backup area, distinct from the
	// encrypted /chat-ingest path.
	Line Ingestor
	// LineControl, when set, serves GET /line-control with the LINE on/off
	// intent the phone wrote to /LINE/control.json, so line-push backs up only
	// while the switch is on.
	LineControl func() (bool, error)
}

func Handler(token, tmpRoot string, maxBytes int64, ingest, chat Ingestor, control func() (bool, error), hooks ...Hooks) http.Handler {
	mux := http.NewServeMux()
	mux.HandleFunc("/healthz", func(w http.ResponseWriter, r *http.Request) {
		w.Header().Set("Content-Type", "application/json")
		io.WriteString(w, `{"ok":true}`)
	})
	if len(hooks) > 0 && hooks[0].Deletions != nil {
		mux.HandleFunc("/chat-deletions", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				httpErr(w, 405, "GET only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, 401, "bad token")
				return
			}
			result, err := hooks[0].Deletions(r.URL.Query().Get("app"), r.URL.Query().Get("account"))
			if err != nil {
				httpErr(w, 400, "chat deletion policy could not be read")
				return
			}
			writeJSON(w, 200, result)
		})
	}
	if ingest != nil {
		mux.HandleFunc("/ingest", bundleHandler(token, tmpRoot, maxBytes, ingest))
	}
	if chat != nil {
		mux.HandleFunc("/chat-ingest", bundleHandler(token, tmpRoot, maxBytes, chat))
	}
	if len(hooks) > 0 && hooks[0].Line != nil {
		mux.HandleFunc("/line-ingest", bundleHandler(token, tmpRoot, maxBytes, hooks[0].Line))
	}
	if len(hooks) > 0 && hooks[0].LineControl != nil {
		mux.HandleFunc("/line-control", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				w.Header().Set("Allow", "GET")
				httpErr(w, http.StatusMethodNotAllowed, "GET only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, http.StatusUnauthorized, "bad token")
				return
			}
			on, err := hooks[0].LineControl()
			if err != nil {
				httpErr(w, http.StatusInternalServerError, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, Control{OK: true, Backup: on})
		})
	}
	if len(hooks) > 0 && hooks[0].Plan != nil {
		mux.HandleFunc("/chat-plan", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodPost {
				httpErr(w, http.StatusMethodNotAllowed, "POST only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, http.StatusUnauthorized, "bad token")
				return
			}
			b, err := io.ReadAll(http.MaxBytesReader(w, r.Body, maxPlanBytes))
			if err != nil {
				httpErr(w, http.StatusBadRequest, "invalid manifest")
				return
			}
			needed, err := hooks[0].Plan(b)
			if err != nil {
				httpErr(w, http.StatusInternalServerError, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, map[string]any{"ok": true, "version": 1, "needed": needed})
		})
	}
	if len(hooks) > 0 && hooks[0].Fetch != nil {
		mux.HandleFunc("/chat-fetch", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				httpErr(w, http.StatusMethodNotAllowed, "GET only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, http.StatusUnauthorized, "bad token")
				return
			}
			q := r.URL.Query()
			data, err := hooks[0].Fetch(q.Get("app"), q.Get("account"), q.Get("file"))
			if err != nil {
				httpErr(w, http.StatusBadRequest, "archive file could not be read")
				return
			}
			w.Header().Set("Content-Type", "application/octet-stream")
			w.Header().Set("Content-Length", fmt.Sprint(len(data)))
			w.Write(data)
		})
	}
	if control != nil {
		mux.HandleFunc("/chat-control", func(w http.ResponseWriter, r *http.Request) {
			if r.Method != http.MethodGet {
				w.Header().Set("Allow", "GET")
				httpErr(w, http.StatusMethodNotAllowed, "GET only")
				return
			}
			if !authOK(r, token) {
				httpErr(w, http.StatusUnauthorized, "bad token")
				return
			}
			on, err := control()
			if err != nil {
				httpErr(w, http.StatusInternalServerError, err.Error())
				return
			}
			writeJSON(w, http.StatusOK, Control{OK: true, Backup: on})
		})
	}
	return mux
}

func Serve(addr, token, tmpRoot string, maxBytes int64, ingest, chat Ingestor, control func() (bool, error), hooks ...Hooks) error {
	srv := &http.Server{Addr: addr, Handler: Handler(token, tmpRoot, maxBytes, ingest, chat, control, hooks...), IdleTimeout: 120 * time.Second, ReadHeaderTimeout: 15 * time.Second}
	return srv.ListenAndServe()
}

// bundleHandler authenticates, unpacks one bundle and runs ingest on it.
func bundleHandler(token, tmpRoot string, maxBytes int64, ingest Ingestor) http.HandlerFunc {
	return func(w http.ResponseWriter, r *http.Request) {
		if r.Method != http.MethodPost {
			httpErr(w, http.StatusMethodNotAllowed, "POST only")
			return
		}
		if !authOK(r, token) {
			httpErr(w, http.StatusUnauthorized, "bad token")
			return
		}
		body := r.Body
		if maxBytes > 0 {
			body = http.MaxBytesReader(w, r.Body, maxBytes)
		}
		u, err := Unpack(body, tmpRoot, maxBytes)
		if err != nil {
			httpErr(w, http.StatusBadRequest, err.Error())
			return
		}
		defer os.RemoveAll(u.Dir)
		res, err := ingest(u)
		if err != nil {
			res.OK = false
			res.Error = err.Error()
			writeJSON(w, http.StatusInternalServerError, res)
			return
		}
		res.OK = true
		writeJSON(w, http.StatusOK, res)
	}
}

func authOK(r *http.Request, token string) bool {
	got := strings.TrimPrefix(r.Header.Get("Authorization"), "Bearer ")
	if token == "" || got == "" {
		return false
	}
	return subtle.ConstantTimeCompare([]byte(got), []byte(token)) == 1
}

func httpErr(w http.ResponseWriter, code int, msg string) {
	writeJSON(w, code, Result{OK: false, Error: msg})
}

func writeJSON(w http.ResponseWriter, code int, v any) {
	w.Header().Set("Content-Type", "application/json")
	w.WriteHeader(code)
	_ = json.NewEncoder(w).Encode(v)
}
