package main

import (
	"bytes"
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"fmt"
	"net/http"
	"net/http/httptest"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync/atomic"
	"testing"
	"time"

	"github.com/nbd-wtf/go-nostr"
)

func fileSha(data []byte) string {
	sum := sha256.Sum256(data)
	return hex.EncodeToString(sum[:])
}

func filesOn(t *testing.T, take, give bool) {
	t.Helper()
	setCopyFiles(take, give)
	markCopySynced(copyNotedMark, copyNotedAlways)
	t.Cleanup(func() { setCopyFiles(false, false) })
}

func ownFile(owner string, data []byte, typ string) copyFile {
	return copyFile{SHA256: fileSha(data), Pubkey: owner, Type: typ, Size: strconv.Itoa(len(data)), CreatedAt: time.Now().Unix() - 60}
}

func putPath(f copyFile, offset int) string {
	q := url.Values{"offset": {strconv.Itoa(offset)}, "size": {f.Size}, "pubkey": {f.Pubkey}, "type": {f.Type}, "created_at": {fmt.Sprint(f.CreatedAt)}}
	return "/copy/v2/sync/file/" + f.SHA256 + "?" + q.Encode()
}

func askWant(t *testing.T, do func(string, string, []byte) *httptest.ResponseRecorder, files ...copyFile) copyWantAnswer {
	t.Helper()
	body, _ := json.Marshal(map[string]any{"files": files})
	rec := do(http.MethodPost, "/copy/v2/sync/files/want", body)
	var out copyWantAnswer
	if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &out) != nil {
		t.Fatalf("want: %d %s", rec.Code, rec.Body)
	}
	return out
}

// twoVaults: B is the open vault (its files, records and marks); A answers
// from its own blob folder and record store.
type twoVaults struct {
	t       *testing.T
	owner   testKey
	aBlobs  string
	aStore  DBBackend
	srv     *copyServer
	url     string
	puts    atomic.Int64
	failPut atomic.Int64 // cut every PUT after this many (0 = never)
}

func newTwoVaults(t *testing.T) *twoVaults {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	_, s := copySyncPair(t, owner)
	v := &twoVaults{t: t, owner: owner, srv: s, aBlobs: t.TempDir() + "/"}
	v.aStore = fallbackBackend(filepath.Join(t.TempDir(), "blossom"))
	if err := v.aStore.Init(); err != nil {
		t.Fatal(err)
	}
	t.Cleanup(v.aStore.Close)
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.Method == http.MethodPut && strings.HasPrefix(r.URL.Path, "/copy/v2/sync/file/") {
			if n, at := v.puts.Add(1), v.failPut.Load(); at > 0 && n > at {
				panic(http.ErrAbortHandler)
			}
		}
		rec := httptest.NewRecorder()
		v.onA(func() { s.ServeHTTP(rec, r) })
		w.WriteHeader(rec.Code)
		_, _ = w.Write(rec.Body.Bytes())
	}))
	t.Cleanup(ts.Close)
	v.url = ts.URL
	return v
}

// onA runs f as A. B's client waits for the answer, so the two never overlap.
func (v *twoVaults) onA(f func()) {
	path, db := config.BlossomPath, blossomDB
	config.BlossomPath, blossomDB = v.aBlobs, v.aStore
	defer func() { config.BlossomPath, blossomDB = path, db }()
	f()
}

func (v *twoVaults) onAHas(sha string) (file bool, records int) {
	v.onA(func() { file, records = copyBlobFile(sha) != "", blobRecords(v.t, sha) })
	return
}

func (v *twoVaults) sync() (copySyncResult, error) {
	return newCopyClient("npub1peer", v.url).sync(context.Background())
}

// The device that copied hands over its own files in the same catch-up, over
// the token it already had. No new pairing.
func TestCatchUpSendsOwnFilesToTheOtherDevice(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	big := bytes.Repeat([]byte("0123456789abcdef"), (2*copyPutMax+1000)/16)
	sha := addBlob(t, v.owner.pk, big)
	stranger := addBlob(t, newTestKey(t).pk, []byte("someone else's"))
	res, err := v.sync()
	if err != nil || res.FilesSent != 1 {
		t.Fatalf("sent %d files, err %v", res.FilesSent, err)
	}
	if file, records := v.onAHas(sha); !file || records != 1 {
		t.Fatalf("A has file=%v records=%d", file, records)
	}
	if file, _ := v.onAHas(stranger); file {
		t.Fatal("a file that is not the owner's was sent")
	}
	if v.puts.Load() != 3 {
		t.Fatalf("%d pieces, want 3", v.puts.Load())
	}
	if _, err := v.sync(); err != nil || v.puts.Load() != 3 {
		t.Fatalf("the next round sent it again (%d pieces, err %v)", v.puts.Load(), err)
	}
}

// Switched off on either side: nothing moves and nothing is marked sent, so
// switching it on later brings the older files too.
func TestCatchUpSendsNothingWhenEitherSideIsOff(t *testing.T) {
	v := newTwoVaults(t)
	sha := addBlob(t, v.owner.pk, []byte("a photo"))
	for _, sw := range [][2]bool{{false, true}, {true, false}, {false, false}} {
		filesOn(t, sw[0], sw[1])
		if res, err := v.sync(); err != nil || res.FilesSent != 0 {
			t.Fatalf("take=%v give=%v: sent %d, err %v", sw[0], sw[1], res.FilesSent, err)
		}
	}
	if copySyncedAt("npub1peer"+copySyncSentMark) != 0 {
		t.Fatal("a round that sent nothing was marked as sent")
	}
	filesOn(t, true, true)
	if res, err := v.sync(); err != nil || res.FilesSent != 1 {
		t.Fatalf("after switching on: %d, err %v", res.FilesSent, err)
	}
	if file, _ := v.onAHas(sha); !file {
		t.Fatal("not sent")
	}
}

// A send cut in the middle goes on from the bytes A holds.
func TestCutSendCarriesOn(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	sha := addBlob(t, v.owner.pk, bytes.Repeat([]byte{7}, 4*copyPutMax))
	v.failPut.Store(2)
	if _, err := v.sync(); copyErrorCode(err) != "unreachable" {
		t.Fatalf("a cut send: %v", err)
	}
	if copySyncedAt("npub1peer") == 0 || copySyncedAt("npub1peer"+copySyncSentMark) != 0 {
		t.Fatal("the round's own mark must stay, the sent mark must not be set")
	}
	v.failPut.Store(0)
	v.puts.Store(0)
	if res, err := v.sync(); err != nil || res.FilesSent != 1 {
		t.Fatalf("sent %d, err %v", res.FilesSent, err)
	}
	if v.puts.Load() != 2 {
		t.Fatalf("%d pieces after the cut, want the 2 that were missing", v.puts.Load())
	}
	if file, _ := v.onAHas(sha); !file {
		t.Fatal("not there")
	}
}

// What the receiver refuses: a file it deleted, one taken off this device,
// another account's, a wrong offset, bytes that are not the file.
func TestReceiverDecidesWhatItTakes(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	_, do := copySyncServerFor(t, owner)
	deleted, removed := ownFile(owner.pk, []byte("deleted here"), "image/jpeg"), ownFile(owner.pk, []byte("off this phone"), "image/jpeg")
	foreign, good := ownFile(newTestKey(t).pk, []byte("not mine"), "image/jpeg"), ownFile(owner.pk, []byte("good photo"), "image/jpeg")
	keepCopyDelete(blobDeleteAuth(t, owner, nostr.Now(), deleted.SHA256), owner.pk, time.Now())
	_ = os.WriteFile(copyRemovedHereFile, []byte(`{"byAccount":{"`+owner.pk+`":["`+removed.SHA256+`"]}}`), 0o600)

	if out := askWant(t, do, good); out.Take || len(out.Want) != 0 {
		t.Fatalf("switched off, but wants %+v", out)
	}
	if rec := do(http.MethodPut, putPath(good, 0), []byte("good photo")); rec.Code != http.StatusForbidden {
		t.Fatalf("switched off, but took a file: %d", rec.Code)
	}
	filesOn(t, true, false)
	out := askWant(t, do, deleted, removed, foreign, good)
	if !out.Take || len(out.Want) != 1 || out.Want[0].SHA256 != good.SHA256 {
		t.Fatalf("wants %+v, only the good one is right", out)
	}
	for name, c := range map[string]struct {
		f    copyFile
		data string
	}{"deleted": {deleted, "deleted here"}, "removed": {removed, "off this phone"}, "foreign": {foreign, "not mine"}} {
		if rec := do(http.MethodPut, putPath(c.f, 0), []byte(c.data)); rec.Code != http.StatusForbidden || copyBlobFile(c.f.SHA256) != "" {
			t.Errorf("%s: %d", name, rec.Code)
		}
	}
	if rec := do(http.MethodPut, putPath(good, 5), []byte("photo")); rec.Code != http.StatusConflict {
		t.Fatalf("wrong offset: %d", rec.Code)
	}
	if rec := do(http.MethodPut, putPath(good, 0), []byte("evil photo")); rec.Code != http.StatusUnprocessableEntity || copyBlobFile(good.SHA256) != "" {
		t.Fatalf("wrong bytes: %d", rec.Code)
	}
	// Deleted while it comes: the last piece does not make it real.
	if rec := do(http.MethodPut, putPath(good, 0), []byte("good ")); rec.Code != 200 {
		t.Fatalf("first piece: %d", rec.Code)
	}
	keepCopyDelete(blobDeleteAuth(t, owner, nostr.Now(), good.SHA256), owner.pk, time.Now())
	if rec := do(http.MethodPut, putPath(good, 5), []byte("photo")); rec.Code != http.StatusForbidden || copyBlobFile(good.SHA256) != "" {
		t.Fatalf("a file deleted while it came was stored: %d", rec.Code)
	}
}

// A removed device can neither ask, send, nor be called, and a rank-only
// token does not reach the new paths.
func TestRemovedDeviceMovesNoFiles(t *testing.T) {
	v := newTwoVaults(t)
	filesOn(t, true, true)
	sha := addBlob(t, v.owner.pk, []byte("a photo"))
	raw := []byte("sent by a removed device")
	f := ownFile(v.owner.pk, raw, "image/jpeg")
	s, do := copySyncServerFor(t, v.owner)
	s.tokens[0].Device = testDevice
	s.revoke(testDevice)
	if rec := do(http.MethodPut, putPath(f, 0), raw); rec.Code != http.StatusUnauthorized || copyBlobFile(f.SHA256) != "" {
		t.Fatalf("removed device sent a file: %d", rec.Code)
	}
	if rec := do(http.MethodPost, "/copy/v2/sync/files/want", []byte(`{"files":[]}`)); rec.Code != http.StatusUnauthorized {
		t.Fatalf("removed device asked: %d", rec.Code)
	}
	s2, do2 := copySyncServerFor(t, v.owner)
	s2.tokens[0].Scope = copyScopeRank
	if rec := do2(http.MethodPut, putPath(f, 0), raw); rec.Code != http.StatusUnauthorized {
		t.Fatalf("a rank token sent a file: %d", rec.Code)
	}

	// This side: the peer was taken out of My Devices.
	self, devices := meshDevices.self, meshDevices.devices
	t.Cleanup(func() { meshDevices.self, meshDevices.devices = self, devices })
	gone := newTestKey(t).pk
	meshDevices.self, meshDevices.devices = newTestKey(t).pk, map[string]string{testDevice: "phone"}
	saveCopyPeerToken(gone, copyRandomHex(32))
	if _, err := newCopyClient(gone, v.url).sync(context.Background()); copyErrorCode(err) != "auth_refused" {
		t.Fatalf("caught up with a removed device: %v", err)
	}
	if file, _ := v.onAHas(sha); file {
		t.Fatal("a removed device got a file")
	}
}

// A pull cut in the middle asks only for the rest.
func TestCutPullCarriesOn(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	data := bytes.Repeat([]byte("abcdefgh"), 100_000)
	f := ownFile(owner.pk, data, "video/mp4")
	var ranges []string
	cut := true
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		ranges = append(ranges, r.Header.Get("Range"))
		if cut {
			w.Header().Set("Content-Length", strconv.Itoa(len(data)))
			_, _ = w.Write(data[:300_000])
			w.(http.Flusher).Flush()
			panic(http.ErrAbortHandler)
		}
		http.ServeContent(w, r, "", time.Time{}, bytes.NewReader(data))
	}))
	t.Cleanup(ts.Close)
	c := newCopyClient("npub1peer", ts.URL)
	if _, err := c.syncFile(context.Background(), f, nil); err == nil {
		t.Fatal("a cut pull went unnoticed")
	}
	held := copyPartSize(copyPartPath(f.SHA256, "npub1peer"))
	if held == 0 {
		t.Fatal("nothing kept of a cut pull")
	}
	cut = false
	if got, err := c.syncFile(context.Background(), f, nil); err != nil || !got {
		t.Fatalf("got=%v err=%v", got, err)
	}
	if want := fmt.Sprintf("bytes=%d-", held); ranges[1] != want {
		t.Fatalf("asked %q, want %q", ranges[1], want)
	}
	if copyBlobFile(f.SHA256) == "" || blobRecords(t, f.SHA256) != 1 {
		t.Fatal("file or record missing")
	}
}

// A silent line is cut as unreachable, so the app tries again.
func TestSilentPullIsUnreachable(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	prev := copyIdleTimeout
	copyIdleTimeout = 100 * time.Millisecond
	t.Cleanup(func() { copyIdleTimeout = prev })
	stop := make(chan struct{})
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		_, _ = w.Write([]byte("a few bytes"))
		w.(http.Flusher).Flush()
		<-stop
	}))
	t.Cleanup(ts.Close)
	t.Cleanup(func() { close(stop) })
	_, err := newCopyClient("npub1peer", ts.URL).syncFile(context.Background(), ownFile(owner.pk, []byte("x"), ""), nil)
	if copyErrorCode(err) != "unreachable" {
		t.Fatalf("%v (%s)", err, copyErrorCode(err))
	}
}

// A site's files keep a record on the receiver, are offered on, and their
// links still never run as a page.
func TestSitePagesArriveAndGoOnInert(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	filesOn(t, true, false)
	_, do := copySyncServerFor(t, owner)
	for typ, body := range map[string]string{
		"text/html; charset=utf-8": "<!doctype html><script>alert(1)</script>", "text/javascript": "alert(1)",
		"image/svg+xml": "<svg xmlns='http://www.w3.org/2000/svg'><script>1</script></svg>", "application/xml": "<?xml version='1.0'?><a/>",
	} {
		f := ownFile(owner.pk, []byte(body), typ)
		if rec := do(http.MethodPut, putPath(f, 0), []byte(body)); rec.Code != 200 {
			t.Fatalf("%s: %d", typ, rec.Code)
		}
		if got := storedBlobType(f.SHA256); got != blobInertType {
			t.Errorf("%s stored as %q", typ, got)
		}
		for _, ext := range []string{"", "html", "js", "svg", "xml", "xhtml"} {
			if ct := blossomContentType(f.SHA256, ext); inertBlobType(ct) != ct || strings.Contains(ct, "html") {
				t.Errorf("%s at .%s is served as %q", typ, ext, ct)
			}
		}
		if rec := do(http.MethodGet, "/copy/v2/sync/file/"+f.SHA256, nil); rec.Code != 200 || rec.Body.String() != body {
			t.Errorf("%s can't be passed on: %d", typ, rec.Code)
		}
	}
	files, _, err := copyOwnFilesSince(context.Background(), 0, 0, "")
	if err != nil || len(files) != 4 {
		t.Fatalf("offers %d files, err %v", len(files), err)
	}
}

// A page that arrived before this fix is there without a record: the next
// round files it, without fetching it again.
func TestPageWithoutARecordIsPutRight(t *testing.T) {
	owner := newTestKey(t)
	openDeletesVault(t, owner.pk)
	body := []byte("<!doctype html>hello")
	f := ownFile(owner.pk, body, "text/html")
	if err := os.WriteFile(config.BlossomPath+f.SHA256, body, 0o600); err != nil {
		t.Fatal(err)
	}
	c := newCopyClient("npub1peer", "http://127.0.0.1:1")
	if _, err := c.syncFile(context.Background(), f, nil); err != nil || blobRecords(t, f.SHA256) != 1 {
		t.Fatalf("records %d, err %v", blobRecords(t, f.SHA256), err)
	}
}

// A was closed after building: B carries on with the same copy. One whose
// device was removed is gone.
func TestBuiltCopyOutlivesARestart(t *testing.T) {
	owner, other := newTestKey(t), newTestKey(t)
	srcDir, built, _ := buildOnA(t, owner, other, bytes.Repeat([]byte("0123456789abcdef"), (2*copyChunkSize)/16))
	ts, aCache, _ := copyFromA(t, srcDir, built, nil)
	openCopyVault(t, owner.pk)
	copyPollEvery = 10 * time.Millisecond
	t.Cleanup(func() { copyPollEvery = 2 * time.Second })
	c := newCopyClient("npub1peer", ts.URL)
	c.free = func(string) (uint64, bool) { return 1 << 40, true }
	id, err := c.start(context.Background(), startProof(t, owner, nostr.Now(), "/copy/v2/start"))
	if err != nil {
		t.Fatal(err)
	}
	if _, err := c.waitReady(context.Background(), id); err != nil {
		t.Fatal(err)
	}
	restarted := func() *copyServer {
		s := newTestCopyServer(nil)
		s.cacheDir = aCache
		return s
	}
	s := restarted()
	for i := 0; ; i++ { // job.json is written just after the copy is ready
		if _, err := os.Stat(filepath.Join(aCache, id, copyJobFile)); err == nil {
			break
		} else if i > 200 {
			t.Fatal("no job file")
		}
		time.Sleep(10 * time.Millisecond)
	}
	s.sweepNow()
	req := copyReq(http.MethodGet, "/copy/v2/"+id, nil)
	req.Header.Set("Authorization", "Bearer "+c.token)
	rec := httptest.NewRecorder()
	s.ServeHTTP(rec, req)
	var m copyManifest
	if rec.Code != 200 || json.Unmarshal(rec.Body.Bytes(), &m) != nil || m.ZipKey != built.ZipKey {
		t.Fatalf("after a restart: %d %s", rec.Code, rec.Body)
	}
	_ = os.WriteFile(copyTokensFile, []byte("[]"), 0o600)
	restarted().sweepNow()
	if copyCacheEntries(aCache) != 0 {
		t.Fatal("a copy nobody may read any more was kept")
	}
}

// B cut while A still builds: the next try asks for the same copy.
func TestCutWhileBuildingKeepsTheSameCopy(t *testing.T) {
	owner := newTestKey(t)
	openCopyVault(t, owner.pk)
	copyPollEvery = 10 * time.Millisecond
	t.Cleanup(func() { copyPollEvery = 2 * time.Second })
	id, starts, asked := strings.Repeat("a1", 16), 0, []string{}
	first, stopFirst := context.WithCancel(context.Background())
	defer stopFirst()
	second, stopSecond := context.WithCancel(context.Background())
	defer stopSecond()
	stop := stopFirst
	ts := httptest.NewServer(http.HandlerFunc(func(w http.ResponseWriter, r *http.Request) {
		if r.URL.Path == "/copy/v2/start" {
			starts++
			copyJSON(w, 200, map[string]string{"id": id, "token": strings.Repeat("b2", 32), "state": "building"})
			return
		}
		asked = append(asked, r.URL.Path)
		copyJSON(w, 200, copyManifest{V: 2, ID: id, State: "building"})
		stop()
	}))
	t.Cleanup(ts.Close)
	if err := newCopyClient("npub1peer", ts.URL).run(first, "proof"); copyErrorCode(err) != "cancelled" {
		t.Fatalf("%v", err)
	}
	stop, asked = stopSecond, nil
	_ = newCopyClient("npub1peer", ts.URL).run(second, "")
	if starts != 1 || len(asked) == 0 || asked[0] != "/copy/v2/"+id {
		t.Fatalf("starts=%d asked=%v", starts, asked)
	}
}
