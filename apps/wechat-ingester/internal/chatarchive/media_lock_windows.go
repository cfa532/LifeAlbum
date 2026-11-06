//go:build windows

package chatarchive

import (
	"fmt"
	"os"
	"syscall"
	"unsafe"
)

func lockMedia(path string) (func() error, error) {
	f, err := os.OpenFile(path, os.O_CREATE|os.O_RDWR, 0600)
	if err != nil {
		return nil, err
	}
	lock := syscall.NewLazyDLL("kernel32.dll").NewProc("LockFileEx")
	unlock := syscall.NewLazyDLL("kernel32.dll").NewProc("UnlockFileEx")
	overlapped := new(syscall.Overlapped)
	ok, _, _ := lock.Call(f.Fd(), 3, 0, 1, 0, uintptr(unsafe.Pointer(overlapped)))
	if ok == 0 {
		f.Close()
		return nil, fmt.Errorf("another WeChat attachment capture is active")
	}
	return func() error {
		_, _, _ = unlock.Call(f.Fd(), 0, 1, 0, uintptr(unsafe.Pointer(overlapped)))
		return f.Close()
	}, nil
}
