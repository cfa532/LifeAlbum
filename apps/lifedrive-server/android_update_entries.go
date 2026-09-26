package lapp

import (
	"encoding/json"
	"fmt"
	"os"
	"sort"
	"strings"

	"Leither/lapi"
)

const (
	androidPackageExt  = "lifedrive.android-package/v1"
	androidPackageMark = "LifeDrive Android direct update"
	androidPackageFile = "lifeDrive.android-update.apk"
	androidMaximumSize = int64(512 * 1024 * 1024)
)

type androidUpdateManifest struct {
	Enabled     bool   `json:"enabled"`
	VersionCode int64  `json:"versionCode"`
	VersionName string `json:"versionName"`
	Size        int64  `json:"size"`
	SHA256      string `json:"sha256"`
	CID         string `json:"cid"`
	Mission     string `json:"mission"`
}

type lifeDriveReleaseManifest struct {
	AndroidUpdate androidUpdateManifest `json:"androidUpdate"`
}

type androidProvider struct {
	address string
	score   int64
}

type mimeiPublisher interface {
	MiMeiPublish(sid, dhts, mid string) ([]lapi.DhtReply, error)
}

func installedAndroidUpdate(c *ctx) (*androidUpdateManifest, error) {
	raw, err := c.api.BEReadFile("lifedrive-release.json", "web")
	if err != nil {
		return nil, err
	}
	if len(raw) == 0 || len(raw) > 16*1024 {
		return nil, fmt.Errorf("invalid LifeDrive release manifest size")
	}
	var release lifeDriveReleaseManifest
	if json.Unmarshal(raw, &release) != nil {
		return nil, fmt.Errorf("invalid LifeDrive release manifest")
	}
	update := release.AndroidUpdate
	if !update.Enabled {
		return &update, nil
	}
	update.SHA256 = strings.ToLower(update.SHA256)
	if update.VersionCode < 1 || update.VersionCode > 2147483647 || !validUpdateName(update.VersionName) ||
		update.Size < 1 || update.Size > androidMaximumSize || !validSHA256(update.SHA256) || !validSharedCID(update.CID) ||
		(update.Mission != "minor" && update.Mission != "major" && update.Mission != "critical") {
		return nil, fmt.Errorf("invalid enabled Android update metadata")
	}
	return &update, nil
}

func validUpdateName(value string) bool {
	if value == "" || len(value) > 64 || strings.TrimSpace(value) != value {
		return false
	}
	for i := 0; i < len(value); i++ {
		if value[i] < 0x20 || value[i] > 0x7e {
			return false
		}
	}
	return true
}

func validSHA256(value string) bool {
	if len(value) != 64 {
		return false
	}
	for i := 0; i < len(value); i++ {
		if !((value[i] >= '0' && value[i] <= '9') || (value[i] >= 'a' && value[i] <= 'f')) {
			return false
		}
	}
	return true
}

func androidPackageID(c *ctx) (string, string, error) {
	sid, err := authSID(c)
	if err != nil {
		return "", "", err
	}
	mid, err := c.api.MMCreate(sid, c.str("aid"), androidPackageExt, androidPackageMark, fileType, driveRight)
	if err != nil {
		return "", "", err
	}
	return sid, mid, nil
}

// android_update_info mirrors Tweet's check_upgrade contract while retaining
// an explicit release flag and verification metadata for the direct APK.
func entryAndroidUpdateInfo(c *ctx) (any, error) {
	update, err := installedAndroidUpdate(c)
	if err != nil {
		return nil, err
	}
	if !update.Enabled {
		return ok(c, map[string]any{"enabled": false}), nil
	}
	_, mid, err := androidPackageID(c)
	if err != nil {
		return nil, err
	}
	return ok(c, map[string]any{
		"enabled": true, "version_code": update.VersionCode, "version_name": update.VersionName,
		"package_id": mid, "size": update.Size, "sha256": update.SHA256, "mission": update.Mission,
	}), nil
}

// android_update_publish is deliberately argument-free. It can only attach
// and publish the immutable CID embedded in this installed server release, so
// a remote caller cannot redirect the well-known package MiMei.
func entryAndroidUpdatePublish(c *ctx) (any, error) {
	update, err := installedAndroidUpdate(c)
	if err != nil {
		return nil, err
	}
	if !update.Enabled {
		return nil, fmt.Errorf("Android update is disabled")
	}
	sid, mid, err := androidPackageID(c)
	if err != nil {
		return nil, err
	}
	root, err := leitherRootDirectory()
	if err != nil {
		return nil, err
	}
	path := joinUnixPath(root, androidPackageFile)
	info, err := os.Stat(path)
	if err != nil || !info.Mode().IsRegular() || info.Size() != update.Size {
		return nil, fmt.Errorf("staged Android package does not match release metadata")
	}
	handle, err := c.api.MFPath2TempID(sid, path)
	if err != nil {
		return nil, err
	}
	defer closeHandle(c, handle)
	cid, err := c.api.MFTemp2Ipfs(handle, "")
	if err != nil {
		return nil, err
	}
	if cid != update.CID {
		return nil, fmt.Errorf("staged Android package CID does not match release metadata")
	}
	if _, err = c.api.MFSetCid(sid, mid, cid); err != nil {
		return nil, err
	}
	publisher, supported := c.api.(mimeiPublisher)
	if !supported {
		return nil, fmt.Errorf("MiMeiPublish is unavailable")
	}
	if _, err = publisher.MiMeiPublish(sid, "", mid); err != nil {
		return nil, err
	}
	return ok(c, map[string]any{"published": true, "package_id": mid}), nil
}

// android_update_providers is Tweet's provider-resolution step scoped to the
// one deterministic package ID advertised by this application.
func entryAndroidUpdateProviders(c *ctx) (any, error) {
	update, err := installedAndroidUpdate(c)
	if err != nil {
		return nil, err
	}
	if !update.Enabled {
		return ok(c, map[string]any{"providers": []string{}}), nil
	}
	_, mid, err := androidPackageID(c)
	if err != nil {
		return nil, err
	}
	if c.str("package_id") != mid {
		return nil, fmt.Errorf("unknown Android update package")
	}
	providers, err := androidPackageProviders(c, mid)
	if err != nil {
		return nil, err
	}
	addresses := make([]string, 0, len(providers))
	for _, provider := range providers {
		addresses = append(addresses, provider.address)
	}
	return ok(c, map[string]any{"providers": addresses}), nil
}

func androidPackageProviders(c *ctx, mid string) ([]androidProvider, error) {
	raw, err := c.api.GetVar("", "mmprovsips", mid)
	if err != nil {
		return nil, err
	}
	text, _ := raw.(string)
	if text == "" {
		return []androidProvider{}, nil
	}
	var decoded any
	if json.Unmarshal([]byte(text), &decoded) != nil {
		return nil, fmt.Errorf("invalid Android package provider data")
	}
	if inner, ok := decoded.(string); ok {
		if json.Unmarshal([]byte(inner), &decoded) != nil {
			return nil, fmt.Errorf("invalid nested Android package provider data")
		}
	}
	groups, ok := decoded.([]any)
	if !ok {
		return nil, fmt.Errorf("invalid Android package provider groups")
	}
	providers := []androidProvider{}
	seen := map[string]bool{}
	for _, groupValue := range groups {
		group, ok := groupValue.([]any)
		if !ok {
			return nil, fmt.Errorf("invalid Android package provider group")
		}
		for _, pairValue := range group {
			pair, ok := pairValue.([]any)
			if !ok || len(pair) < 2 {
				return nil, fmt.Errorf("invalid Android package provider")
			}
			address, _ := pair[0].(string)
			score, _ := pair[1].(float64)
			if address == "" || len(address) > 256 || strings.ContainsAny(address, "\x00\r\n\t ") {
				return nil, fmt.Errorf("invalid Android package provider address")
			}
			if !seen[address] {
				seen[address] = true
				providers = append(providers, androidProvider{address: address, score: int64(score)})
			}
		}
	}
	sort.SliceStable(providers, func(i, j int) bool { return providers[i].score < providers[j].score })
	return providers, nil
}
