//go:build !linux

package main

import "os"

// ttyFlush: the box is Linux; a dev build elsewhere skips it.
func ttyFlush(*os.File) {}
