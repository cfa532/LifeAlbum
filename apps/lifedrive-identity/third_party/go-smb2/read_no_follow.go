package smb2

import (
	"errors"
	. "github.com/hirochachacha/go-smb2/internal/smb2"
	"os"
	"strings"
)

// OpenReadNoFollow refuses SMB reparse points instead of following the server's
// symlink redirect. Parent handles deny delete/rename while opening the leaf,
// closing the Lstat-then-Open race for callers enforcing subtree boundaries.
func (fs *Share) OpenReadNoFollow(name string) (*File, error) {
	name = normPath(name)
	if err := validatePath("open", name, false); err != nil {
		return nil, err
	}
	parts := strings.Split(name, "\\")
	parents := []*File{}
	defer func() {
		for _, p := range parents {
			_ = p.Close()
		}
	}()
	for i := range parts {
		req := &CreateRequest{RequestedOplockLevel: SMB2_OPLOCK_LEVEL_NONE, ImpersonationLevel: Impersonation, DesiredAccess: GENERIC_READ, FileAttributes: FILE_ATTRIBUTE_NORMAL, ShareAccess: FILE_SHARE_READ | FILE_SHARE_WRITE, CreateDisposition: FILE_OPEN, CreateOptions: FILE_OPEN_REPARSE_POINT | FILE_SYNCHRONOUS_IO_NONALERT}
		file, err := fs.createFile(strings.Join(parts[:i+1], "\\"), req, false)
		if err != nil {
			return nil, err
		}
		info, err := file.Stat()
		if err != nil || info.Mode()&os.ModeSymlink != 0 || i < len(parts)-1 && !info.IsDir() {
			_ = file.Close()
			return nil, errors.New("path is unavailable or is a reparse point")
		}
		if i == len(parts)-1 {
			return file, nil
		}
		parents = append(parents, file)
	}
	return nil, errors.New("invalid path")
}
