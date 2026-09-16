package main

import (
	"errors"
	"io"
	"net/http"
	"net/url"
	"path"
	"strings"
	"time"
)

// Leither restricts FilesRm to node administrators, even for a tree created
// by a household user. Use a short-lived local session only for removing this
// service's unpublished staging paths. Reads, copies and CID commits retain
// the household session. Callers hold the drive gate and authorize the user
// before entering here; neither the MID nor the root comes from a request.
func (rt *runtime) removeUploadStage(u *user, target string, recursive bool) error {
	failure := errors.New("lifedrive.drive.staging_cleanup_failed")
	if u == nil || u.State != "active" || !validMID(u.DriveMID) {
		return failure
	}
	root := workRoot(u)
	if path.Clean(target) != target || (target != root && !strings.HasPrefix(target, root+"/")) {
		return failure
	}
	upstream, err := url.Parse(rt.cfg.Upstream)
	if err != nil || upstream.Scheme != "http" || (upstream.Hostname() != "127.0.0.1" && upstream.Hostname() != "::1") || upstream.User != nil || upstream.RawQuery != "" || upstream.Fragment != "" {
		return failure
	}
	upstream.Path = strings.TrimRight(upstream.Path, "/") + "/getvar"
	upstream.RawPath = ""
	upstream.RawQuery = "name=ppt&arg0=1&nojson"
	client := &http.Client{
		Timeout:       10 * time.Second,
		Transport:     &http.Transport{Proxy: nil},
		CheckRedirect: func(*http.Request, []*http.Request) error { return failure },
	}
	defer client.CloseIdleConnections()
	response, err := client.Get(upstream.String())
	if err != nil {
		return failure
	}
	defer response.Body.Close()
	const maxPassport = 64 * 1024
	passport, err := io.ReadAll(io.LimitReader(response.Body, maxPassport+1))
	if err != nil || response.StatusCode != http.StatusOK || len(passport) == 0 || len(passport) > maxPassport {
		return failure
	}
	// Never persist, return or log the local passport/session or RPC errors.
	auth, err := rt.rpc.LoginWithPPT(string(passport))
	if err != nil || auth == nil || auth.Sid == "" {
		return failure
	}
	defer rt.rpc.Logout(auth.Sid, "")
	if err := rt.rpc.FilesRm(auth.Sid, target, recursive, false); err != nil {
		return failure
	}
	return nil
}
