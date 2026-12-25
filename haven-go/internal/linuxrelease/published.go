package linuxrelease

// Reading what is really published: GitHub's release, each package through
// sha256, and the image's digest from the registry. Only public pages, with
// no login, so it sees what a vault sees.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"net/http"
	"net/url"
	"regexp"
	"slices"
	"strings"
	"time"
)

// Source is where releases are. Tests put one on 127.0.0.1.
type Source struct {
	API      string // …/repos/<owner>/<repo>/releases
	Files    string // …/releases/download/
	Registry string // https://ghcr.io
	Say      func(format string, args ...any)
}

const (
	imagePath   = "btcforplebs/nostr-vault-linux"
	maxAnswer   = 16 << 20
	maxManifest = 1 << 20
)

type published struct {
	Tag    string  `json:"tag_name"`
	Draft  bool    `json:"draft"`
	Pre    bool    `json:"prerelease"`
	Body   string  `json:"body"`
	Assets []asset `json:"assets"`
}

type asset struct {
	Name   string `json:"name"`
	Size   int64  `json:"size"`
	Digest string `json:"digest"` // "sha256:…", GitHub's own
}

func (p published) find(name string) (asset, bool) {
	i := slices.IndexFunc(p.Assets, func(a asset) bool { return a.Name == name })
	if i < 0 {
		return asset{}, false
	}
	return p.Assets[i], true
}

// Make downloads every package of the published release tag and lists its size
// and sha256. sums is the build's own SHA256SUMS: a published file that isn't
// the one that was built stops it. without names Kinds the release leaves out;
// anything else missing is an error.
func (s Source) Make(ctx context.Context, tag, notes string, sums map[string]string, without []string) (List, error) {
	notes, err := CleanNotes(notes)
	if err != nil {
		return List{}, err
	}
	for _, k := range without {
		if !slices.Contains(Kinds, k) {
			return List{}, fmt.Errorf("%q is not one of %s", k, strings.Join(Kinds, ", "))
		}
	}
	rel, err := s.release(ctx, tag)
	if err != nil {
		return List{}, err
	}
	if _, ok := rel.find(SignedName); ok {
		return List{}, fmt.Errorf("%s already has a %s", tag, SignedName)
	}
	names := make([]string, len(rel.Assets))
	for i, a := range rel.Assets {
		names[i] = a.Name
	}
	l := List{Tag: tag, Notes: notes, Files: map[string]File{}}
	if l.Version, err = versionOf(names); err != nil {
		return List{}, err
	}
	// Everything that can be told without a download comes first.
	var want []asset
	for _, kind := range Kinds {
		if slices.Contains(without, kind) {
			continue
		}
		for _, name := range packageNames(kind, l.Version) {
			a, ok := rel.find(name)
			if !ok {
				return List{}, fmt.Errorf("%s has no %s (if that is meant: -without %s)", tag, name, kind)
			}
			if sums[name] == "" {
				return List{}, fmt.Errorf("the build's SHA256SUMS has no %s", name)
			}
			want = append(want, a)
		}
	}
	for _, a := range rel.Assets {
		if namedFor.MatchString(a.Name) && !slices.Contains(want, a) {
			s.Say("not in the list: %s", a.Name)
		}
	}
	if !slices.Contains(without, "image") {
		if l.Image, err = s.image(ctx, rel); err != nil {
			return List{}, err
		}
	}
	for _, a := range want {
		f, err := s.hash(ctx, tag, a)
		if err != nil {
			return List{}, err
		}
		if f.SHA256 != sums[a.Name] {
			return List{}, fmt.Errorf("STOP: the published %s is not the file that was built (sha256 %s, the build's is %s)", a.Name, f.SHA256, sums[a.Name])
		}
		s.Say("checked %s", a.Name)
		l.Files[a.Name] = f
	}
	return l, l.check(tag)
}

// Matches checks a signed list against the release as it is published now, by
// the sizes and sha256 GitHub gives, without downloading again.
func (s Source) Matches(ctx context.Context, l List) (alreadySigned bool, err error) {
	rel, err := s.release(ctx, l.Tag)
	if err != nil {
		return false, err
	}
	for name, f := range l.Files {
		a, ok := rel.find(name)
		if !ok {
			return false, fmt.Errorf("%s no longer has %s", l.Tag, name)
		}
		if a.Size != f.Size || a.Digest != "sha256:"+f.SHA256 {
			return false, fmt.Errorf("%s changed after it was signed", name)
		}
	}
	if l.Image != "" {
		now, err := s.image(ctx, rel)
		if err != nil {
			return false, err
		}
		if now != l.Image {
			return false, errors.New("the Docker image changed after it was signed")
		}
	}
	_, alreadySigned = rel.find(SignedName)
	return alreadySigned, nil
}

// SignedFile is the signed list as the release hands it out.
func (s Source) SignedFile(ctx context.Context, tag string) ([]byte, error) {
	return s.get(ctx, s.Files+tag+"/"+SignedName, nil, maxManifest)
}

func (s Source) release(ctx context.Context, tag string) (published, error) {
	var rel published
	if !tagForm.MatchString(tag) {
		return rel, fmt.Errorf("%q is not a Linux release tag (vX.Y.Z-linux; vaults skip betas)", tag)
	}
	b, err := s.get(ctx, s.API+"/tags/"+tag, nil, maxAnswer)
	if err != nil {
		return rel, fmt.Errorf("the release %s (is it published?): %w", tag, err)
	}
	if err := json.Unmarshal(b, &rel); err != nil {
		return rel, fmt.Errorf("GitHub's answer: %w", err)
	}
	if rel.Tag != tag || rel.Draft || rel.Pre {
		return rel, fmt.Errorf("%s is a draft or a pre-release: publish it first", tag)
	}
	return rel, nil
}

func (s Source) hash(ctx context.Context, tag string, a asset) (File, error) {
	// "+" as GitHub writes it, and as the vault asks for it.
	resp, err := s.open(ctx, s.Files+tag+"/"+strings.ReplaceAll(url.PathEscape(a.Name), "+", "%2B"), nil)
	if err != nil {
		return File{}, err
	}
	defer resp.Body.Close()
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(resp.Body, maxPackage+1))
	if err != nil {
		return File{}, fmt.Errorf("%s: %w", a.Name, err)
	}
	if n != a.Size {
		return File{}, fmt.Errorf("%s: got %d bytes, GitHub says it has %d", a.Name, n, a.Size)
	}
	return File{SHA256: hex.EncodeToString(h.Sum(nil)), Size: n}, nil
}

var imageInNotes = regexp.MustCompile(`ghcr\.io/btcforplebs/nostr-vault-linux:([0-9A-Za-z._-]+)@(sha256:[0-9a-f]{64})`)

// image is the release's image by digest. The digest is counted here from what
// the registry answers, has to hold both machines, and has to be the one the
// image build wrote into the release notes.
func (s Source) image(ctx context.Context, rel published) (string, error) {
	version := strings.TrimPrefix(rel.Tag, "v")
	noted := ""
	for _, m := range imageInNotes.FindAllStringSubmatch(rel.Body, -1) {
		if m[1] == version {
			noted = m[2]
		}
	}
	if noted == "" {
		return "", errors.New("the release notes name no Docker image yet: wait for the image build (if there is none: -without image)")
	}
	b, err := s.get(ctx, s.Registry+"/token?scope=repository:"+imagePath+":pull", nil, maxManifest)
	if err != nil {
		return "", fmt.Errorf("the image registry: %w", err)
	}
	var pass struct {
		Token string `json:"token"`
	}
	if err := json.Unmarshal(b, &pass); err != nil {
		return "", fmt.Errorf("the image registry: %w", err)
	}
	b, err = s.get(ctx, s.Registry+"/v2/"+imagePath+"/manifests/"+version, http.Header{
		"Authorization": {"Bearer " + pass.Token},
		"Accept":        {"application/vnd.oci.image.index.v1+json, application/vnd.docker.distribution.manifest.list.v2+json"},
	}, maxManifest)
	if err != nil {
		return "", fmt.Errorf("the image %s: %w", version, err)
	}
	var index struct {
		Manifests []struct {
			Platform struct {
				OS   string `json:"os"`
				Arch string `json:"architecture"`
			} `json:"platform"`
		} `json:"manifests"`
	}
	if err := json.Unmarshal(b, &index); err != nil {
		return "", fmt.Errorf("the image %s: %w", version, err)
	}
	has := map[string]bool{}
	for _, m := range index.Manifests {
		has[m.Platform.OS+"/"+m.Platform.Arch] = true
	}
	if !has["linux/amd64"] || !has["linux/arm64"] {
		return "", errors.New("the image is not for both amd64 and arm64")
	}
	sum := sha256.Sum256(b)
	digest := "sha256:" + hex.EncodeToString(sum[:])
	if digest != noted {
		return "", fmt.Errorf("STOP: the registry's image is %s, the release notes say %s", digest, noted)
	}
	return "ghcr.io/" + imagePath + "@" + digest, nil
}

var client = &http.Client{
	Transport: &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		TLSHandshakeTimeout:   15 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
	},
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) > 5 || via[0].URL.Scheme == "https" && req.URL.Scheme != "https" {
			return errors.New("refused a redirect")
		}
		return nil
	},
}

func (s Source) open(ctx context.Context, link string, h http.Header) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, link, nil)
	if err != nil {
		return nil, err
	}
	for k, v := range h {
		req.Header[k] = v
	}
	req.Header.Set("User-Agent", "nostr-vault")
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, fmt.Errorf("%s answered %d", req.URL.Host, resp.StatusCode)
	}
	return resp, nil
}

func (s Source) get(ctx context.Context, link string, h http.Header, max int64) ([]byte, error) {
	resp, err := s.open(ctx, link, h)
	if err != nil {
		return nil, err
	}
	defer resp.Body.Close()
	b, err := io.ReadAll(io.LimitReader(resp.Body, max+1))
	if err == nil && int64(len(b)) > max {
		err = errors.New("the answer is too big")
	}
	return b, err
}
