package main

import (
	"encoding/json"
	"fmt"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"time"
)

type datastoreConfigEnvelope struct {
	Datastore struct {
		StorageMax string `json:"StorageMax"`
	} `json:"Datastore"`
}

// storageSetLimit ports the MApp quota update. Household administrator access
// is checked by service.dispatch before entering the native request path.
func (rt *runtime) storageSetLimit(sid string, values map[string]string) (map[string]any, error) {
	gigabytes, err := strconv.ParseUint(strings.TrimSpace(values["storage_max_gb"]), 10, 64)
	if err != nil || gigabytes == 0 || gigabytes > ^uint64(0)/decimalGigabyte {
		return nil, fmt.Errorf("lifedrive.storage.invalid_limit")
	}
	desiredBytes := gigabytes * decimalGigabyte
	if stat := rt.readRepoStat(sid); stat != nil && desiredBytes < stat.RepoSize {
		return nil, fmt.Errorf("lifedrive.storage.limit_below_usage")
	}
	configured := strconv.FormatUint(gigabytes, 10) + "GB"
	if err := rt.writeStorageMax(configured); err != nil {
		return nil, fmt.Errorf("lifedrive.storage.update_failed")
	}
	// Saving the limit does not restart Leither; the caller reports that the
	// new quota takes effect after the operator restarts the node service.
	return rt.storageStatus(sid, configured, desiredBytes, true), nil
}

// Settings asks for this the moment it opens, and it is the reason the device
// list looked broken: it was the one remaining entry on the path to My devices
// that still went back through the interpreter, so it deadlocked for its full
// timeout and everything behind it -- devices.list included -- waited.
//
// Nothing here needs the MApp. The configured maximum is a file beside the
// running Leither service, and usage is a native call.
func (rt *runtime) storageGet(sid string) (map[string]any, error) {
	configured, configuredBytes, err := rt.storageMax()
	if err != nil {
		return nil, fmt.Errorf("lifedrive.storage.configuration_unavailable")
	}
	return rt.storageStatus(sid, configured, configuredBytes, false), nil
}

func (rt *runtime) storageStatus(sid, configured string, configuredBytes uint64, restartRequired bool) map[string]any {
	result := map[string]any{
		"storage_max": configured, "storage_max_bytes": configuredBytes,
		"storage_max_gb":  configuredBytes / decimalGigabyte,
		"usage_available": false, "restart_required": restartRequired,
		"data_distribution": "private-local", "published": false, "provider_advertised": false,
		// The root discoverLeither found from the running process at startup.
		"leither_root": rt.cfg.LeitherRoot,
	}
	// Settings shows the port beside the limit so the owner knows which port to
	// forward on the router: without forwarding, the node is reachable only on
	// the LAN. Read like every other use of it, from Leither's own file.
	if port, found, err := leitherServicePort(rt.cfg.LeitherRoot); err == nil && found {
		result["leither_port"] = port
	}
	if stat := rt.readRepoStat(sid); stat != nil {
		result["used_bytes"] = stat.RepoSize
		result["object_count"] = stat.NumObjects
		result["usage_available"] = true
		if stat.StorageMax > 0 && stat.StorageMax != configuredBytes {
			result["restart_required"] = true
		}
	}
	return result
}

type repositoryStats struct {
	RepoSize   uint64
	StorageMax uint64
	NumObjects uint64
}

func (rt *runtime) readRepoStat(sid string) *repositoryStats {
	value, err := rt.rpc.RepoStat(sid)
	if err != nil {
		return nil
	}
	values, ok := normalize(value).(map[string]any)
	if !ok {
		return nil
	}
	stat := &repositoryStats{}
	for name, target := range map[string]*uint64{
		"RepoSize": &stat.RepoSize, "StorageMax": &stat.StorageMax, "NumObjects": &stat.NumObjects,
	} {
		// Hprose lowercases the first letter of Go struct fields on the wire.
		// Retain support for maps using the original Go field names as well.
		raw, found := values[strings.ToLower(name[:1])+name[1:]]
		if !found {
			raw, found = values[name]
		}
		if !found {
			return nil
		}
		amount, err := strconv.ParseUint(fmt.Sprint(raw), 10, 64)
		if err != nil {
			return nil
		}
		*target = amount
	}
	// Missing or invalid fields mean unavailable usage, never a fabricated zero.
	return stat
}

const decimalGigabyte = uint64(1000 * 1000 * 1000)

// storageMax reads Leither's own datastore configuration, which sits beside the
// service this one was installed next to.
func (rt *runtime) storageMax() (string, uint64, error) {
	data, err := os.ReadFile(filepath.Join(rt.cfg.LeitherRoot, "ds", "config"))
	if err != nil {
		return "", 0, err
	}
	var config datastoreConfigEnvelope
	if err := json.Unmarshal(data, &config); err != nil {
		return "", 0, err
	}
	configured := strings.TrimSpace(config.Datastore.StorageMax)
	amount, err := parseStorageSize(configured)
	if err != nil {
		return "", 0, err
	}
	return configured, amount, nil
}

func parseStorageSize(value string) (uint64, error) {
	upper := strings.ToUpper(strings.TrimSpace(value))
	units := []struct {
		suffix string
		factor uint64
	}{
		{"TIB", 1024 * 1024 * 1024 * 1024}, {"GIB", 1024 * 1024 * 1024},
		{"MIB", 1024 * 1024}, {"KIB", 1024}, {"TB", 1000 * 1000 * 1000 * 1000},
		{"GB", decimalGigabyte}, {"MB", 1000 * 1000}, {"KB", 1000}, {"B", 1},
	}
	for _, unit := range units {
		if !strings.HasSuffix(upper, unit.suffix) {
			continue
		}
		number := strings.TrimSpace(strings.TrimSuffix(upper, unit.suffix))
		amount, err := strconv.ParseUint(number, 10, 64)
		if err != nil || amount == 0 || amount > ^uint64(0)/unit.factor {
			return 0, fmt.Errorf("invalid Leither StorageMax value")
		}
		return amount * unit.factor, nil
	}
	return 0, fmt.Errorf("unsupported Leither StorageMax unit")
}

func (rt *runtime) writeStorageMax(value string) error {
	// Serialize local read-modify-rename operations without holding the service
	// lock or blocking unrelated drive requests.
	rt.storageMu.Lock()
	defer rt.storageMu.Unlock()
	path := filepath.Join(rt.cfg.LeitherRoot, "ds", "config")
	info, err := os.Lstat(path)
	if err != nil {
		return err
	}
	if !info.Mode().IsRegular() {
		return fmt.Errorf("Leither datastore configuration is not a regular file")
	}
	data, err := os.ReadFile(path)
	if err != nil {
		return err
	}
	next, err := replaceStorageMax(data, value)
	if err != nil {
		return err
	}
	temporary := path + ".lifedrive-tmp-" + strconv.FormatInt(time.Now().UnixNano(), 10)
	file, err := os.OpenFile(temporary, os.O_CREATE|os.O_EXCL|os.O_WRONLY, info.Mode().Perm())
	if err != nil {
		return err
	}
	removeTemporary := true
	defer func() {
		if removeTemporary {
			_ = os.Remove(temporary)
		}
	}()
	if _, err = file.Write(next); err == nil {
		err = file.Sync()
	}
	closeErr := file.Close()
	if err == nil {
		err = closeErr
	}
	if err != nil {
		return err
	}
	if err := os.Rename(temporary, path); err != nil {
		return err
	}
	removeTemporary = false
	if directory, err := os.Open(filepath.Dir(path)); err == nil {
		_ = directory.Sync()
		_ = directory.Close()
	}
	return nil
}

func replaceStorageMax(data []byte, value string) ([]byte, error) {
	var config datastoreConfigEnvelope
	if err := json.Unmarshal(data, &config); err != nil {
		return nil, fmt.Errorf("invalid Leither datastore configuration: %w", err)
	}
	currentJSON, _ := json.Marshal(config.Datastore.StorageMax)
	nextJSON, _ := json.Marshal(value)
	source := string(data)
	key := `"StorageMax"`
	keyIndex := strings.Index(source, key)
	if keyIndex < 0 || strings.Index(source[keyIndex+len(key):], key) >= 0 {
		return nil, fmt.Errorf("Leither datastore StorageMax must occur exactly once")
	}
	valueStart := strings.Index(source[keyIndex+len(key):], string(currentJSON))
	if valueStart < 0 {
		return nil, fmt.Errorf("Leither datastore StorageMax is not a string")
	}
	valueStart += keyIndex + len(key)
	next := source[:valueStart] + string(nextJSON) + source[valueStart+len(currentJSON):]
	if err := json.Unmarshal([]byte(next), &config); err != nil || config.Datastore.StorageMax != value {
		return nil, fmt.Errorf("updated Leither datastore configuration did not validate")
	}
	return []byte(next), nil
}
