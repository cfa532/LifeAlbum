package main

import (
	"os"
	"path/filepath"
)

// Config holds runtime options for an ingester run. Everything is local to the
// machine that hosts the WeChat desktop install; nothing here points at a
// network service.
type Config struct {
	// Account selects which logged-in WeChat account to ingest (the wxid
	// prefix, e.g. "wxid_a8mlhnuaal1j22"). Empty means "the only account" or,
	// if several exist, the caller must choose.
	Account string

	// ArchiveRoot is where the durable, portable archive is written. This is
	// the output LifeDrive ingests. It must survive WeChat's own cleanup, so it
	// lives outside the WeChat container.
	ArchiveRoot string

	// ContainerRoot optionally overrides auto-discovery of the WeChat data
	// root (useful for tests or a copied snapshot).
	ContainerRoot string

	// Batch is how many messages to pull per incremental query.
	Batch int
}

// DefaultConfig returns a Config with sensible local defaults.
func DefaultConfig() Config {
	home, _ := os.UserHomeDir()
	return Config{
		ArchiveRoot: filepath.Join(home, "LifeAlbum", "wechat-archive"),
		Batch:       2000,
	}
}
