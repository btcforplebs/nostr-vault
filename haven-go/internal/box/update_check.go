package box

// Finding the newest Linux release and proving it is ours. Nothing is
// installed, and the package that is downloaded to be checked is not kept.
//
//	GET /api/box/update/check  first account: starts a check, answers at once
//	GET /api/box/update        first account: how the last check went (UpdateCheck)
//
// A release is ours when it carries SignedListName: a Nostr event signed by
// one of releaseKeys whose content (releaseList) names the release, its
// version, what's new and each package's size and sha256. All the owner is
// shown comes from that list, never from the release page around it. Without
// a good signature there is no command, only what is wrong.
//
// Both are GETs: a check changes nothing in the vault, and the Linux app's
// signer asks the owner to approve any POST it has no rule for.
//
// GitHub is asked only when the owner asks, never on a timer.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log"
	"net"
	"net/http"
	"net/url"
	"regexp"
	"strconv"
	"strings"
	"sync"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

// Strings, so a test build can point them elsewhere (-ldflags -X). They are
// not settings: nothing in the environment changes who may sign.
var (
	// releaseKeys: the hex pubkeys that may sign a Linux release, by comma.
	// Empty until there is a release key: every release then reads unsigned.
	releaseKeys  = ""
	releasesAPI  = "https://api.github.com/repos/btcforplebs/nostr-vault/releases"
	releaseFiles = "https://github.com/btcforplebs/nostr-vault/releases/download/"
	releasePages = "https://github.com/btcforplebs/nostr-vault/releases/tag/"
)

const (
	// SignedListName is the release file that holds the signed event.
	SignedListName  = "nostr-vault-linux.signed.json"
	releaseListKind = 30078
	releaseListD    = "app.nostrvault.linux.release"

	maxReleasesPage = 16 << 20 // 58 releases are 0.8 MB
	maxSignedList   = 256 << 10
	maxPackage      = 1 << 30
	updateCheckTime = 20 * time.Minute // a 40 MB package on a slow line
)

// The states of an UpdateCheck.
const (
	UpdateIdle        = "idle"         // not checked since the vault started
	UpdateChecking    = "checking"     //
	UpdateCurrent     = "current"      // nothing newer
	UpdateAvailable   = "available"    // newer, signed, and the file matches: Command is set
	UpdateNoPackage   = "noPackage"    // newer and signed, but with no package this system is known to take
	UpdateUnsigned    = "unsigned"     // newer, with no signed list (yet), or this vault knows no release key
	UpdateBadSign     = "badSignature" // newer, and its signed list isn't ours or isn't for it
	UpdateBadFile     = "badFile"      // newer and signed, but the package isn't the one that was signed
	UpdateUnreachable = "unreachable"  // GitHub didn't answer
	UpdateManaged     = "managed"      // a store (Via) updates the box
	UpdateDocker      = "docker"       // a container: it doesn't know its own version, so nothing is looked for
)

// UpdateCheck is the API's answer. Version, Notes, Published, File and Size
// are set only from a list with a good signature; Command only in "available".
type UpdateCheck struct {
	State     string `json:"state"`
	Running   string `json:"running"`
	Unknown   bool   `json:"runningUnknown,omitempty"` // Running isn't a release version, so "newer" can't be told
	Tag       string `json:"tag,omitempty"`
	Page      string `json:"page,omitempty"`
	Version   string `json:"version,omitempty"`
	Notes     string `json:"notes,omitempty"`
	Published int64  `json:"publishedAt,omitempty"`
	System    string `json:"system,omitempty"`
	File      string `json:"file,omitempty"`
	Size      int64  `json:"size,omitempty"`
	Command   string `json:"command,omitempty"`
	CheckedAt int64  `json:"checkedAt,omitempty"`
	Via       string `json:"via,omitempty"`  // managed: the store
	Hook      bool   `json:"hook,omitempty"` // NV_UPDATE_HOOK is set: POST update runs it
}

// releaseList is the signed event's content.
type releaseList struct {
	Tag     string                 `json:"tag"`     // v3.5.4-linux
	Version string                 `json:"version"` // 3.5.4+10050, as the packages are named
	Notes   string                 `json:"notes"`
	Image   string                 `json:"image"` // the Docker image by digest; not used yet
	Files   map[string]releaseFile `json:"files"`
}

type releaseFile struct {
	SHA256 string `json:"sha256"`
	Size   int64  `json:"size"`
}

var (
	linuxTag       = regexp.MustCompile(`^v(\d{1,6})\.(\d{1,6})\.(\d{1,6})-linux$`)
	listVersion    = regexp.MustCompile(`^(\d{1,6}\.\d{1,6}\.\d{1,6})\+(\d{1,9})$`)
	runningVersion = regexp.MustCompile(`^(\d{1,6})\.(\d{1,6})\.(\d{1,6})(?:(?:\+|_p)\d+)?(~[0-9A-Za-z.+~]+)?(?: \([^)]*\))?$`)
	sha256Hex      = regexp.MustCompile(`^[0-9a-f]{64}$`)

	errNoSignedList = errors.New("no signed list")
	errBadSignature = errors.New("the signed list is not ours")
	errBadFile      = errors.New("the package is not the one that was signed")
)

type triple [3]int

func tripleOf(m []string) (t triple) {
	for i := range t {
		t[i], _ = strconv.Atoi(m[i+1])
	}
	return t
}

func (t triple) after(o triple) bool {
	for i := range t {
		if t[i] != o[i] {
			return t[i] > o[i]
		}
	}
	return false
}

// newerThan: the release tag is newer than the running version. A test build
// ("3.5.4+1~debug") is older than its own release. known is false when
// running isn't a release version (the container's is a commit).
func newerThan(tag, running string) (newer, known bool) {
	r := runningVersion.FindStringSubmatch(running)
	if r == nil {
		return true, false
	}
	t, have := tripleOf(linuxTag.FindStringSubmatch(tag)), tripleOf(r)
	return t.after(have) || t == have && r[4] != "", true
}

// updateChecker runs one check at a time and keeps how the last one went.
type updateChecker struct {
	mu     sync.Mutex
	last   UpdateCheck
	seen   string // sha256 of the last package that matched, so asking again doesn't fetch it again
	system func() updateSystem
	client *http.Client
}

func (c *updateChecker) state(running string) UpdateCheck {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.last.State == "" {
		return UpdateCheck{State: UpdateIdle, Running: running}
	}
	return c.last
}

// start begins a check unless one is running, and answers "checking".
func (c *updateChecker) start(running string) UpdateCheck {
	c.mu.Lock()
	defer c.mu.Unlock()
	if c.last.State == UpdateChecking {
		return c.last
	}
	c.last = UpdateCheck{State: UpdateChecking, Running: running}
	go func() {
		ctx, cancel := context.WithTimeout(context.Background(), updateCheckTime)
		defer cancel()
		res, err := c.check(ctx, running)
		if err != nil {
			log.Printf("box: update check: %s: %v", res.State, err)
		} else {
			log.Printf("box: update check: %s %s", res.State, res.Tag)
		}
		res.CheckedAt = time.Now().Unix()
		c.mu.Lock()
		c.last = res
		c.mu.Unlock()
	}()
	return c.last
}

// check looks once. An error is for the log; the answer's State says it too.
func (c *updateChecker) check(ctx context.Context, running string) (UpdateCheck, error) {
	res := UpdateCheck{State: UpdateUnreachable, Running: running}
	tag, err := c.newestTag(ctx)
	if err != nil {
		return res, err
	}
	newer, known := newerThan(tag, running)
	res.Unknown = !known
	res.Tag, res.Page = tag, releasePages+tag
	if !newer {
		res.State = UpdateCurrent
		return res, nil
	}
	list, at, err := c.signedList(ctx, tag)
	switch {
	case errors.Is(err, errNoSignedList):
		res.State = UpdateUnsigned
		return res, err
	case errors.Is(err, errBadSignature):
		res.State = UpdateBadSign
		return res, err
	case err != nil:
		return res, err
	}
	res.Version, res.Notes, res.Published = list.Version, list.Notes, at

	sys := c.find()
	res.System = sys.Kind
	pkg, ok := sys.pick(list)
	if !ok {
		res.State = UpdateNoPackage
		return res, nil
	}
	res.File, res.Size = pkg.Name, pkg.Size
	if err := c.checkFile(ctx, tag, pkg); err != nil {
		if errors.Is(err, errBadFile) {
			res.State = UpdateBadFile
		}
		return res, err
	}
	res.State, res.Command = UpdateAvailable, pkg.Command
	return res, nil
}

func (c *updateChecker) find() updateSystem {
	if c.system != nil {
		return c.system()
	}
	return thisSystem()
}

// newestTag is the highest vX.Y.Z-linux among the published releases. GitHub's
// "Latest" is always the Android app, so it is never asked for.
func (c *updateChecker) newestTag(ctx context.Context) (string, error) {
	best, bestV := "", triple{}
	for page := 1; page <= 5; page++ {
		body, err := c.get(ctx, releasesAPI+"?per_page=100&page="+strconv.Itoa(page), maxReleasesPage)
		if err != nil {
			return "", err
		}
		var rels []struct {
			Tag   string `json:"tag_name"`
			Draft bool   `json:"draft"`
			Pre   bool   `json:"prerelease"`
		}
		if err := json.Unmarshal(body, &rels); err != nil {
			return "", fmt.Errorf("the releases list: %w", err)
		}
		for _, r := range rels {
			m := linuxTag.FindStringSubmatch(r.Tag)
			if m == nil || r.Draft || r.Pre {
				continue
			}
			if v := tripleOf(m); best == "" || v.after(bestV) {
				best, bestV = r.Tag, v
			}
		}
		// Newest first, so a page with one has the newest.
		if best != "" || len(rels) < 100 {
			break
		}
	}
	if best == "" {
		return "", errors.New("GitHub lists no Linux release")
	}
	return best, nil
}

// signedList reads tag's signed list and checks who signed it and that it is
// for this tag. at is when it was signed.
func (c *updateChecker) signedList(ctx context.Context, tag string) (list releaseList, at int64, err error) {
	if releaseKeys == "" {
		return list, 0, fmt.Errorf("%w: this build knows no release key", errNoSignedList)
	}
	raw, err := c.get(ctx, releaseFiles+tag+"/"+SignedListName, maxSignedList)
	var st httpStatus
	if errors.As(err, &st) && st == http.StatusNotFound {
		return list, 0, fmt.Errorf("%w: %s has no %s", errNoSignedList, tag, SignedListName)
	}
	if err != nil {
		return list, 0, err
	}
	var ev nostr.Event
	if err := json.Unmarshal(raw, &ev); err != nil {
		return list, 0, fmt.Errorf("%w: %v", errBadSignature, err)
	}
	if err := checkRelease(&ev, tag, &list); err != nil {
		return releaseList{}, 0, fmt.Errorf("%w: %v", errBadSignature, err)
	}
	return list, int64(ev.CreatedAt), nil
}

func checkRelease(ev *nostr.Event, tag string, list *releaseList) error {
	trusted := false
	for _, k := range strings.Split(releaseKeys, ",") {
		trusted = trusted || k != "" && k == ev.PubKey
	}
	if !trusted {
		return errors.New("signed by a key that may not sign releases")
	}
	// CheckSignature hashes the event itself; it never trusts ev.ID.
	if ok, err := ev.CheckSignature(); err != nil || !ok {
		return fmt.Errorf("the signature does not match (%v)", err)
	}
	// What else this key signs must never pass for a release.
	if d := ev.Tags.GetD(); ev.Kind != releaseListKind || d != releaseListD {
		return fmt.Errorf("signed, but not as a release (kind %d, d %q)", ev.Kind, d)
	}
	if err := json.Unmarshal([]byte(ev.Content), list); err != nil {
		return err
	}
	// An older release's list under a newer tag would hand out the older one.
	v := listVersion.FindStringSubmatch(list.Version)
	if list.Tag != tag || v == nil || "v"+v[1]+"-linux" != tag {
		return fmt.Errorf("it is for %q (version %q), not %s", list.Tag, list.Version, tag)
	}
	for name, f := range list.Files {
		if !sha256Hex.MatchString(f.SHA256) || f.Size <= 0 || f.Size > maxPackage {
			return fmt.Errorf("no good size and sha256 for %q", name)
		}
	}
	return nil
}

// checkFile downloads the package through sha256 and keeps none of it.
func (c *updateChecker) checkFile(ctx context.Context, tag string, pkg updatePackage) error {
	c.mu.Lock()
	seen := c.seen == pkg.SHA256
	c.mu.Unlock()
	if seen {
		return nil
	}
	resp, err := c.open(ctx, packageURL(tag, pkg.Name))
	if err != nil {
		return err
	}
	defer resp.Body.Close()
	h := sha256.New()
	n, err := io.Copy(h, io.LimitReader(resp.Body, pkg.Size+1))
	if err != nil {
		return err
	}
	if got := hex.EncodeToString(h.Sum(nil)); n != pkg.Size || got != pkg.SHA256 {
		return fmt.Errorf("%w: %s is %d bytes, sha256 %s", errBadFile, pkg.Name, n, got)
	}
	c.mu.Lock()
	c.seen = pkg.SHA256
	c.mu.Unlock()
	return nil
}

// packageURL: GitHub's own link, "+" written %2B as GitHub writes it.
func packageURL(tag, name string) string {
	return releaseFiles + tag + "/" + strings.ReplaceAll(url.PathEscape(name), "+", "%2B")
}

// httpStatus is an answer other than 200.
type httpStatus int

func (s httpStatus) Error() string { return "answered " + strconv.Itoa(int(s)) }

var updateClient = &http.Client{
	Transport: &http.Transport{
		Proxy:                 http.ProxyFromEnvironment,
		DialContext:           (&net.Dialer{Timeout: 15 * time.Second}).DialContext,
		TLSHandshakeTimeout:   15 * time.Second,
		ResponseHeaderTimeout: 30 * time.Second,
		IdleConnTimeout:       30 * time.Second,
	},
	// GitHub sends files from another host; never on to plain http.
	CheckRedirect: func(req *http.Request, via []*http.Request) error {
		if len(via) > 5 || via[0].URL.Scheme == "https" && req.URL.Scheme != "https" {
			return errors.New("refused a redirect")
		}
		return nil
	},
}

func (c *updateChecker) open(ctx context.Context, link string) (*http.Response, error) {
	req, err := http.NewRequestWithContext(ctx, http.MethodGet, link, nil)
	if err != nil {
		return nil, err
	}
	req.Header.Set("User-Agent", "nostr-vault") // GitHub refuses a request without one
	client := c.client
	if client == nil {
		client = updateClient
	}
	resp, err := client.Do(req)
	if err != nil {
		return nil, err
	}
	if resp.StatusCode != http.StatusOK {
		resp.Body.Close()
		return nil, fmt.Errorf("%s: %w", req.URL.Host, httpStatus(resp.StatusCode))
	}
	return resp, nil
}

func (c *updateChecker) get(ctx context.Context, link string, max int64) ([]byte, error) {
	resp, err := c.open(ctx, link)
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
