package main

import (
	"errors"
	"sort"
	"strconv"
)

// Ask Leither for real history rather than counting only replies that reached
// this process: initialization and commits with lost replies count too.
func (rt *runtime) containerVersions(sid, mid string) ([]string, error) {
	raw, err := rt.rpc.GetVar(sid, "mmversions", mid)
	if err != nil {
		return nil, err
	}
	entries := []string{}
	switch values := raw.(type) {
	case nil:
	case []string:
		entries = values
	case []any:
		for _, value := range values {
			item, ok := value.(string)
			if !ok {
				return nil, errors.New("invalid container version list")
			}
			entries = append(entries, item)
		}
	default:
		return nil, errors.New("invalid container version list")
	}
	versions := []string{}
	seen := map[string]bool{}
	for _, v := range entries {
		if v == "cur" || v == "last" || v == "release" {
			continue
		}
		if _, err := strconv.ParseUint(v, 10, 64); err != nil {
			return nil, errors.New("unknown container version format")
		}
		if !seen[v] {
			versions = append(versions, v)
			seen[v] = true
		}
	}
	sort.Slice(versions, func(i, j int) bool {
		a, _ := strconv.ParseUint(versions[i], 10, 64)
		b, _ := strconv.ParseUint(versions[j], 10, 64)
		return a < b
	})
	// A last alias without a numbered history is not evidence of an empty drive.
	if len(versions) == 0 {
		for _, v := range entries {
			if v == "last" {
				return nil, errors.New("committed container history unavailable")
			}
		}
	}
	return versions, nil
}
