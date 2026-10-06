module lifedrive-identity

go 1.23.0

require (
	github.com/fasthttp/websocket v1.5.0
	github.com/hirochachacha/go-smb2 v1.1.0
	github.com/hprose/hprose-golang/v3 v3.0.16
	golang.org/x/crypto v0.41.0
	golang.org/x/sys v0.35.0
)

require (
	github.com/andot/complexconv v1.0.0 // indirect
	github.com/andybalholm/brotli v1.0.4 // indirect
	github.com/geoffgarside/ber v1.1.0 // indirect
	github.com/google/uuid v1.3.0 // indirect
	github.com/klauspost/compress v1.15.0 // indirect
	github.com/modern-go/reflect2 v1.0.2 // indirect
	github.com/savsgio/gotils v0.0.0-20211223103454-d0aaa54c5899 // indirect
	github.com/valyala/bytebufferpool v1.0.0 // indirect
	github.com/valyala/fasthttp v1.37.0 // indirect
	golang.org/x/net v0.42.0 // indirect
	golang.org/x/text v0.28.0 // indirect
)

// Pending SMB responses are handled according to MS-SMB2 3.2.5.1.3.
replace github.com/hirochachacha/go-smb2 => ./third_party/go-smb2
