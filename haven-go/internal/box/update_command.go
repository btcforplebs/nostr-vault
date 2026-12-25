package box

// Which package this machine takes, and the command that installs it. The
// command checks the signed sha256 itself, on the owner's machine, before
// anything runs as root. The box never runs it.

import (
	"os"
	"path/filepath"
	"regexp"
	"runtime"
	"strings"
)

// updateSystem is how this vault was installed.
type updateSystem struct {
	Kind  string // "deb", "rpm", "arch", "alpine", "flatpak", "docker", or "" when it isn't known
	Arch  string // Go's name: amd64, arm64
	Scope string // flatpak: "--user", "--system", or "" (Flatpak then asks)
}

type updatePackage struct {
	Name, SHA256 string
	Size         int64
	Command      string
}

func thisSystem() updateSystem {
	exe, _ := os.Executable()
	return systemAt("/", exe, runtime.GOARCH)
}

// systemAt reads it from the files under root. exe says which build this is:
// the packages, the Flatpak and the image each keep havend in their own place.
func systemAt(root, exe, arch string) updateSystem {
	s := updateSystem{Arch: arch}
	switch filepath.Dir(exe) {
	case "/app/lib/nostr-vault":
		if info, err := os.ReadFile(filepath.Join(root, ".flatpak-info")); err == nil {
			s.Kind, s.Scope = "flatpak", flatpakScope(string(info))
		}
	case "/app/bin":
		s.Kind = "docker"
	case "/usr/lib/nostr-vault":
		// Fedora's image-based systems (Silverblue) have no dnf install.
		if _, err := os.Stat(filepath.Join(root, "run/ostree-booted")); err == nil {
			return s
		}
		rel, _ := os.ReadFile(filepath.Join(root, "etc/os-release"))
		s.Kind = packageKind(string(rel))
	}
	return s
}

// packageKind reads os-release: ID, then the systems it says it is like.
func packageKind(osRelease string) string {
	var id, like string
	for _, line := range strings.Split(osRelease, "\n") {
		k, v, _ := strings.Cut(strings.TrimSpace(line), "=")
		v = strings.Trim(v, `"'`)
		switch k {
		case "ID":
			id = v
		case "ID_LIKE":
			like = v
		}
	}
	for _, name := range append([]string{id}, strings.Fields(like)...) {
		switch name {
		case "debian", "ubuntu":
			return "deb"
		case "fedora", "rhel":
			return "rpm"
		case "arch":
			return "arch"
		case "alpine":
			return "alpine"
		}
	}
	return ""
}

func flatpakScope(info string) string {
	for _, line := range strings.Split(info, "\n") {
		path, ok := strings.CutPrefix(strings.TrimSpace(line), "app-path=")
		switch {
		case !ok:
		case strings.HasPrefix(path, "/var/lib/flatpak/"):
			return "--system"
		case strings.Contains(path, "/.local/share/flatpak/"):
			return "--user"
		}
	}
	return ""
}

var signedImage = regexp.MustCompile(`^ghcr\.io/btcforplebs/nostr-vault-linux@sha256:[0-9a-f]{64}$`)

// pick finds this system's package in a checked list. The name is made here
// and looked up, never read from the list, so only a name of ours (and a
// sha256 that is 64 hex digits) ever gets into the command.
func (s updateSystem) pick(l releaseList) (updatePackage, bool) {
	if s.Kind == "docker" {
		if !signedImage.MatchString(l.Image) {
			return updatePackage{}, false
		}
		return updatePackage{Command: "NV_IMAGE=" + l.Image + " docker compose up -d"}, true
	}
	machine := map[string]string{"amd64": "x86_64", "arm64": "aarch64"}[s.Arch]
	if machine == "" {
		return updatePackage{}, false
	}
	var name, install string
	switch v := l.Version; s.Kind {
	case "deb":
		name, install = "nostr-vault_"+v+"_"+s.Arch+".deb", "sudo apt install ./"
	case "rpm":
		name, install = "nostr-vault-"+v+"-1."+machine+".rpm", "sudo dnf install ./"
	case "arch":
		name, install = "nostr-vault-"+v+"-1-"+machine+".pkg.tar.zst", "sudo pacman -U ./"
	case "alpine":
		name, install = "nostr-vault-"+strings.Replace(v, "+", "_p", 1)+"-r0."+machine+".apk", "apk add --allow-untrusted ./"
	case "flatpak":
		name, install = "nostr-vault-"+v+"-"+machine+".flatpak", strings.TrimSpace("flatpak install "+s.Scope)+" ./"
	default:
		return updatePackage{}, false
	}
	f, ok := l.Files[name]
	if !ok {
		return updatePackage{}, false
	}
	return updatePackage{Name: name, SHA256: f.SHA256, Size: f.Size,
		Command: "curl -fL -o " + name + " " + packageURL(l.Tag, name) +
			" && echo '" + f.SHA256 + "  " + name + "' | sha256sum -c - && " + install + name}, true
}
