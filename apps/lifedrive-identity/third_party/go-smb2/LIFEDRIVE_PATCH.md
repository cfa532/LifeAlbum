# Local SMB dependency patch

Source: github.com/hirochachacha/go-smb2 v1.1.0, copied from the Go module cache.
Only production Go sources, internal packages, module metadata, and LICENSE are
included. Upstream copyright and license are preserved.

Change: `conn.go`, `tryVerify`, skips signature verification for interim
`STATUS_PENDING` responses as required by MS-SMB2 section 3.2.5.1.3:
https://learn.microsoft.com/en-us/openspecs/windows_protocols/ms-smb2/36172e53-ac81-48fb-b2e3-caa3761b9157

The existing request matching and pending-response handling remain in use.
Signature checks on final replies and the application's signing requirement for
registered users remain unchanged. This fixes intermittent Samba read failures
reported as "invalid response error: signing required" while disk I/O is pending.

Remove the local replacement when adopting an upstream release with this fix.

`read_no_follow.go` adds read-only opens that refuse SMB reparse redirects and
hold parent handles without FILE_SHARE_DELETE until the leaf is open. Live
network shares use this to prevent symlink/junction traversal and parent rename
races from escaping the selected folder. Registered-user signing remains required.
