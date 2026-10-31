package main

import "flag"

// newFlags builds a FlagSet that reports parse errors to the caller rather than
// exiting, so main stays in control of exit codes.
func newFlags(name string) *flag.FlagSet {
	return flag.NewFlagSet(name, flag.ContinueOnError)
}
