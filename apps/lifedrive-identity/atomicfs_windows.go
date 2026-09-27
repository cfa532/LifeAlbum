//go:build windows

package main

import "golang.org/x/sys/windows"

func replaceFile(source, destination string) error {
	from, err := windows.UTF16PtrFromString(source)
	if err != nil {
		return err
	}
	to, err := windows.UTF16PtrFromString(destination)
	if err != nil {
		return err
	}
	return windows.MoveFileEx(from, to, windows.MOVEFILE_REPLACE_EXISTING|windows.MOVEFILE_WRITE_THROUGH)
}

// Windows has no directory handle fsync equivalent. The temporary file is
// flushed before MoveFileEx, whose WRITE_THROUGH flag requests durable replace.
func syncDirectory(string) error { return nil }
