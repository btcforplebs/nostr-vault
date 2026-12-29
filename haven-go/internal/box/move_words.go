package box

import (
	"errors"
	"fmt"
	"io/fs"
	"os"
	"os/user"
	"path/filepath"
	"strings"
	"syscall"
)

// What Move vault says when it can't: whole sentences, shown as they are on
// the box's page (web-vault/src/box/sections/StorageSection.jsx).

func outsideRoot(root string) error {
	return fmt.Errorf("Your vault can only move to a drive mounted in %[1]s. Mount the drive there first, for example at %[1]s/ssd, then use %[1]s/ssd/nostr-vault.", root)
}

// tryWrite makes and removes a folder where the vault would go: in target when
// it is there, else beside it. Nothing of the vault is touched.
func tryWrite(target string) error {
	dir := target
	if _, err := os.Lstat(target); errors.Is(err, fs.ErrNotExist) {
		dir = filepath.Dir(target)
	}
	try, err := os.MkdirTemp(dir, ".nostr-vault-try-")
	if err != nil {
		return err
	}
	return os.Remove(try)
}

// plainMoveError says what stopped a move to target, and what to do about it.
func plainMoveError(err error, target string) error {
	switch {
	case errors.Is(err, fs.ErrPermission):
		return fmt.Errorf("The vault runs as its own user, %[1]s, and can't write to %[2]s. On the box, run this, then move again: sudo mkdir -p %[3]s && sudo chown %[1]s: %[3]s",
			runsAs(), target, shellWord(target))
	case errors.Is(err, syscall.ENOSPC):
		return fmt.Errorf("The drive with %s filled up.", target)
	case errors.Is(err, syscall.EROFS):
		return fmt.Errorf("The drive with %s is read-only.", target)
	case errors.Is(err, syscall.EIO), errors.Is(err, syscall.ENODEV), errors.Is(err, syscall.ENXIO):
		return fmt.Errorf("The drive with %s, or the one your vault is on, stopped answering. Check that both are connected.", target)
	}
	return fmt.Errorf("The copy to %s didn't work: %v.", target, err)
}

func runsAs() string {
	if u, err := user.Current(); err == nil && u.Username != "" {
		return u.Username
	}
	return "nvvault"
}

// shellWord is s as one word of a shell command.
func shellWord(s string) string {
	if strings.Trim(s, "abcdefghijklmnopqrstuvwxyzABCDEFGHIJKLMNOPQRSTUVWXYZ0123456789/._-+@") == "" {
		return s
	}
	return "'" + strings.ReplaceAll(s, "'", `'\''`) + "'"
}

// humanBytes is n as the box's page writes sizes (web-vault/src/box/format.js).
func humanBytes(n uint64) string {
	f, units := float64(n), []string{"B", "KB", "MB", "GB", "TB"}
	i := 0
	for f >= 1000 && i < len(units)-1 {
		f /= 1000
		i++
	}
	if f >= 100 || i == 0 {
		return fmt.Sprintf("%.0f %s", f, units[i])
	}
	return fmt.Sprintf("%.1f %s", f, units[i])
}
