//go:build !(js && wasm)

package main

// Files both ways, and in pieces (mesh sync fixes, 2026-12-26).
//
// Only the device that copied from the other holds a token, so only it runs
// the catch-up. It always pulled files and never handed over its own: the
// device that showed its code first never got the other's photos. Now the same
// catch-up also sends (sendFiles), over the token and link it already has, so
// devices paired before need no new scan:
//
//	POST /copy/v2/sync/files/want {"files":[copyFile, …]}  (copyWantMax at most)
//	  -> {"take":bool,"want":[{"sha256":…,"have":<bytes held>}, …]}
//	PUT  /copy/v2/sync/file/<sha256>?offset=&size=&pubkey=&type=&created_at=
//	  <at most copyPutMax bytes from offset>
//	  -> {"have":<bytes held>,"done":bool}, 409 with have for another offset
//
// The receiver decides. It takes files only when its app said it keeps them
// (SetCopyFilesC, off until then), only its own accounts', and never one on
// its delete list or taken off this device. It checks all of that again
// before the last piece makes the file real. A device from before answers
// 404, and nothing is sent.
//
// Either way a cut file carries on from the bytes held in copyPartsDir.

import (
	"context"
	"crypto/sha256"
	"encoding/hex"
	"encoding/json"
	"errors"
	"fmt"
	"io"
	"log/slog"
	"net/http"
	"net/url"
	"os"
	"path/filepath"
	"strconv"
	"strings"
	"sync"
	"sync/atomic"
	"time"

	"github.com/fiatjaf/eventstore"
	"github.com/nbd-wtf/go-nostr"
)

const (
	// copyPartsDir holds files that arrived in part, next to copyInDir.
	copyPartsDir = "copyparts"
	// copyPartsKeep: a part nothing was added to for this long goes.
	copyPartsKeep = 7 * 24 * time.Hour
	copyWantMax   = 500
	copyPutMax    = 1 << 20
	// copySyncSentMark keys the last round that sent everything.
	copySyncSentMark = "#sent"
	// The last rounds that listed every file, not only the recent ones: a
	// file can arrive here long after its record's date (from a third device,
	// or a site page whose record was refused before).
	copySyncAllFilesMark = "#allfiles"
	copySyncAllSentMark  = "#allsent"
	copyAllFilesEvery    = 24 * time.Hour
)

// copyIdleTimeout: a transfer that moves no byte for this long is cut. No
// limit on the whole: a big video on a slow line may take hours. Shorter in
// tests.
var copyIdleTimeout = 60 * time.Second

// copyFilesTake: another device's catch-up may put its files here ("Keep
// everything", and Wi-Fi when only on Wi-Fi). copyFilesGive: this device's
// catch-up sends its files. Both off until the app says (SetCopyFilesC); a
// box turns both on at start (startBoxControlFromEnv).
var copyFilesTake, copyFilesGive atomic.Bool

// ─── parts ─────────────────────────────────────────────────────────────────

var (
	copyPartMu    sync.Mutex
	copyPartLocks = map[string]*sync.Mutex{}
)

// lockCopyPart: one writer per part. A sender that lost its link may come
// back while its last request is still being read.
func lockCopyPart(path string) func() {
	copyPartMu.Lock()
	l := copyPartLocks[path]
	if l == nil {
		l = &sync.Mutex{}
		copyPartLocks[path] = l
	}
	copyPartMu.Unlock()
	l.Lock()
	return l.Unlock
}

// copyPartPath: from's part of sha. Named per device, so two that send the
// same file never write into each other's.
func copyPartPath(sha, from string) string {
	return filepath.Join(copyPartsDir, sha+"."+copyPeerKey(from)+".part")
}

func copyPartSize(path string) int64 {
	st, err := os.Stat(path)
	if err != nil {
		return 0
	}
	return st.Size()
}

// addToCopyPart appends r to the part and returns what it then holds. Bytes
// that came before an error stay.
func addToCopyPart(path string, r io.Reader) (int64, error) {
	if err := os.MkdirAll(copyPartsDir, 0o700); err != nil {
		return 0, err
	}
	f, err := os.OpenFile(path, os.O_CREATE|os.O_WRONLY|os.O_APPEND, 0o600)
	if err != nil {
		return 0, err
	}
	_, err = io.Copy(f, r)
	if cerr := f.Close(); err == nil {
		err = cerr
	}
	return copyPartSize(path), err
}

// finishCopyPart moves a whole part to its place when its bytes hash to sha.
// False, and the part gone, when they don't.
func finishCopyPart(path, sha string) (bool, error) {
	f, err := os.Open(path)
	if err != nil {
		return false, err
	}
	h := sha256.New()
	_, err = io.Copy(h, f)
	f.Close()
	if err != nil {
		return false, err
	}
	if hex.EncodeToString(h.Sum(nil)) != sha {
		_ = os.Remove(path)
		return false, nil
	}
	if copyBlobFile(sha) != "" { // it came another way meanwhile
		return true, os.Remove(path)
	}
	if os.Rename(path, config.BlossomPath+sha) == nil {
		return true, nil
	}
	// Another disk: copied over, checked again on the way.
	f, err = os.Open(path)
	if err != nil {
		return false, err
	}
	defer f.Close()
	ok, err := storeCopyBlob(sha, f)
	if err == nil {
		_ = os.Remove(path)
	}
	return ok, err
}

// sweepCopyParts drops parts nothing was added to for copyPartsKeep.
func sweepCopyParts(now time.Time) {
	entries, _ := os.ReadDir(copyPartsDir)
	for _, e := range entries {
		if info, err := e.Info(); err == nil && strings.HasSuffix(e.Name(), ".part") && now.Sub(info.ModTime()) > copyPartsKeep {
			_ = os.Remove(filepath.Join(copyPartsDir, e.Name()))
		}
	}
}

// ─── records ───────────────────────────────────────────────────────────────

// putCopyFileRecord files f's record, in Keep's shape. A page or script type
// goes in inert (importBlobRecord). Already there: nothing changes.
func putCopyFileRecord(ctx context.Context, f copyFile) error {
	if blossomDB == nil {
		return nil
	}
	rec := &nostr.Event{PubKey: f.Pubkey, Kind: 24242, CreatedAt: nostr.Timestamp(f.CreatedAt),
		Tags: nostr.Tags{{"x", f.SHA256}, {"type", f.Type}, {"size", f.Size}}}
	rec.ID = rec.GetID()
	if importBlobRecord(ctx, blossomDB, rec, time.Now()) == restoreFailed {
		return errors.New("blob record not stored")
	}
	return nil
}

// copyFileRecorded: whether f's account has a record of it here.
func copyFileRecorded(ctx context.Context, f copyFile) bool {
	if blossomDB == nil {
		return true
	}
	ch, err := blossomDB.QueryEvents(eventstore.SetNegentropy(ctx), nostr.Filter{Authors: []string{f.Pubkey}, Kinds: []int{24242}, Tags: nostr.TagMap{"x": []string{f.SHA256}}})
	if err != nil {
		return true
	}
	found := false
	for range ch {
		found = true
	}
	return found
}

// copyMayKeep: f may be on this device. Its account is one of this vault's
// own, and the owner neither deleted it nor took it off this device.
func copyMayKeep(f copyFile, accounts map[string]bool, deleted map[string]int64) bool {
	return isBlobHash(f.SHA256) && accounts[f.Pubkey] &&
		time.Unix(f.CreatedAt, 0).Before(time.Now().Add(importFutureSlack)) &&
		!copyIsDeleted(deleted, f.SHA256, f.Pubkey, f.CreatedAt) && !copyIsRemovedHere(f.SHA256)
}

// ─── the receiver of sent files ────────────────────────────────────────────

type copyWanted struct {
	SHA256 string `json:"sha256"`
	Have   int64  `json:"have"`
}

type copyWantAnswer struct {
	Take bool         `json:"take"`
	Want []copyWanted `json:"want"`
}

type copyPutAnswer struct {
	Have int64 `json:"have"`
	Done bool  `json:"done"`
}

func (s *copyServer) serveFilesWant(w http.ResponseWriter, r *http.Request, tokenHash string) {
	var in struct{ Files []copyFile }
	if err := json.NewDecoder(io.LimitReader(r.Body, 1<<20)).Decode(&in); err != nil || len(in.Files) > copyWantMax {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	// While the removals can't be read nothing is taken: the sender keeps its
	// place and offers again.
	deleted, err := copyRemovalsRead()
	out := copyWantAnswer{Take: copyFilesTake.Load() && err == nil, Want: []copyWanted{}}
	if out.Take {
		accounts, device := copyAccounts(), s.tokenDevice(tokenHash)
		noted := copyNotedFrom()
		for _, f := range in.Files {
			if !copyMayKeep(f, accounts, deleted) {
				continue
			}
			if copyBlobFile(f.SHA256) != "" {
				_ = putCopyFileRecord(r.Context(), f)
				continue
			}
			if copyMaybeRemoved(r.Context(), f, noted) {
				continue
			}
			out.Want = append(out.Want, copyWanted{SHA256: f.SHA256, Have: copyPartSize(copyPartPath(f.SHA256, device))})
		}
	}
	copyJSON(w, http.StatusOK, out)
}

func (s *copyServer) servePutFile(w http.ResponseWriter, r *http.Request, tokenHash, sha string) {
	q := r.URL.Query()
	offset, err1 := strconv.ParseInt(q.Get("offset"), 10, 64)
	size, err2 := strconv.ParseInt(q.Get("size"), 10, 64)
	at, err3 := strconv.ParseInt(q.Get("created_at"), 10, 64)
	if err1 != nil || err2 != nil || err3 != nil || offset < 0 || size < offset {
		http.Error(w, "bad request", http.StatusBadRequest)
		return
	}
	f := copyFile{SHA256: sha, Pubkey: q.Get("pubkey"), Type: q.Get("type"), Size: strconv.FormatInt(size, 10), CreatedAt: at}
	mayTake := func() bool {
		deleted, err := copyRemovalsRead()
		return err == nil && copyFilesTake.Load() && copyMayKeep(f, copyAccounts(), deleted)
	}
	if !mayTake() {
		http.Error(w, "not taken here", http.StatusForbidden)
		return
	}
	path := copyPartPath(sha, s.tokenDevice(tokenHash))
	defer lockCopyPart(path)()
	if copyBlobFile(sha) != "" {
		_ = os.Remove(path)
		_ = putCopyFileRecord(r.Context(), f)
		copyJSON(w, http.StatusOK, copyPutAnswer{Have: size, Done: true})
		return
	}
	if copyMaybeRemoved(r.Context(), f, copyNotedFrom()) {
		http.Error(w, "not taken here", http.StatusForbidden)
		return
	}
	have := copyPartSize(path)
	if have > size { // a part of something else
		_ = os.Remove(path)
		have = 0
	}
	if have != offset {
		copyJSON(w, http.StatusConflict, copyPutAnswer{Have: have})
		return
	}
	if free, ok := freeBytes("."); ok && free < uint64(size-have)+copyHeadroom {
		http.Error(w, "no_space", http.StatusInsufficientStorage)
		return
	}
	have, err := addToCopyPart(path, io.LimitReader(r.Body, min(copyPutMax, size-offset)))
	if err != nil {
		http.Error(w, "write failed", http.StatusInternalServerError)
		return
	}
	if have < size {
		copyJSON(w, http.StatusOK, copyPutAnswer{Have: have})
		return
	}
	// Whole. Deleted, unpaired or switched off while it came: it stays out.
	if _, ok := s.bearer(r); !ok || !mayTake() {
		_ = os.Remove(path)
		http.Error(w, "not taken here", http.StatusForbidden)
		return
	}
	wasHere := copyBlobFile(sha) != ""
	ok, err := finishCopyPart(path, sha)
	if err != nil {
		http.Error(w, "write failed", http.StatusInternalServerError)
		return
	}
	if !ok {
		http.Error(w, "hash_mismatch", http.StatusUnprocessableEntity)
		return
	}
	// A failed record is put right by the next round's want list.
	kept, err := settleCopyFile(r.Context(), f, wasHere)
	if !kept {
		http.Error(w, "not taken here", http.StatusForbidden)
		return
	}
	if err != nil {
		slog.Error("copy: sent file has no record yet", "sha256", sha, "error", err)
	}
	copyJSON(w, http.StatusOK, copyPutAnswer{Have: have, Done: true})
}

// ─── the client ────────────────────────────────────────────────────────────

// copyPeerRemoved: peer is a mesh device the owner took out of My Devices.
// Its token to us went with it; this stops us from still calling it. An
// Archy vault has no mesh key, and before the app named the set nobody has.
func copyPeerRemoved(peer string) bool {
	if strings.HasPrefix(strings.TrimSpace(peer), copyArchyPeer) || meshDevices.selfKey() == "" {
		return false
	}
	hex := meshKeyHex(peer)
	return hex != "" && hex != meshDevices.selfKey() && !meshDevices.paired(hex)
}

func copySyncedAt(key string) int64 {
	copySyncMu.Lock()
	defer copySyncMu.Unlock()
	return loadCopySync()[copyPeerKey(key)]
}

// filesSince: from when to list files. Everything when the last round that
// did (allMark) is a day old, else since.
func filesSince(allMark string, since int64) (from int64, all bool) {
	if time.Since(time.Unix(copySyncedAt(allMark), 0)) >= copyAllFilesEvery {
		return 0, true
	}
	return since, false
}

// idleReader cuts its request when no byte comes for copyIdleTimeout.
type idleReader struct {
	r      io.Reader
	timer  *time.Timer
	cancel context.CancelFunc
	body   io.Closer
}

func (i *idleReader) Read(p []byte) (int, error) {
	n, err := i.r.Read(p)
	if n > 0 {
		i.timer.Reset(copyIdleTimeout)
	}
	return n, err
}

func (i *idleReader) Close() error {
	i.timer.Stop()
	err := i.body.Close()
	i.cancel()
	return err
}

// get is do for a GET whose body may take long: only silence cuts it.
func (c *copyClient) get(ctx context.Context, path, byteRange string) (*http.Response, error) {
	rctx, cancel := context.WithCancel(ctx)
	timer := time.AfterFunc(copyIdleTimeout, cancel)
	slow := *c
	client := *c.http
	client.Timeout = 0
	slow.http = &client
	header := map[string]string{}
	if byteRange != "" {
		header["Range"] = byteRange
	}
	resp, err := slow.do(rctx, http.MethodGet, path, header, nil)
	if err != nil {
		timer.Stop()
		cancel()
		if ctx.Err() == nil && errors.Is(err, context.Canceled) {
			return nil, errors.New("no answer") // silence, not a stop: unreachable
		}
		return nil, err
	}
	resp.Body = &idleReader{r: resp.Body, timer: timer, cancel: cancel, body: resp.Body}
	return resp, nil
}

// cutError: a read cut by silence is a lost link (unreachable), not a stop.
func cutError(ctx context.Context, err error) error {
	if err != nil && ctx.Err() == nil && errors.Is(err, context.Canceled) {
		return errors.New("the transfer went silent")
	}
	return err
}

// syncFile fetches one own file A listed, from where an earlier round got
// to, unless it is here already, was deleted, or the owner removed it from
// this device. False when A answers 404 (not its own file, or gone) or the
// bytes don't match the hash: retrying would bring the same, so it does not
// hold the round back. Any other answer (a 5xx, a busy A) is an error, so the
// round stays unrecorded and the file stays in the window (Tron #1864).
// errCopyNoFit when it does not fit: its part goes, so a full disk gets
// its space back.
func (c *copyClient) syncFile(ctx context.Context, f copyFile, deleted map[string]int64) (bool, error) {
	if !isBlobHash(f.SHA256) || copyIsDeleted(deleted, f.SHA256, f.Pubkey, f.CreatedAt) || copyIsRemovedHere(f.SHA256) {
		return false, nil
	}
	if copyBlobFile(f.SHA256) != "" {
		// Here, but maybe with no record: a site page's was refused before.
		if copyAccounts()[f.Pubkey] && !copyFileRecorded(ctx, f) {
			return false, putCopyFileRecord(ctx, f)
		}
		return false, nil
	}
	path := copyPartPath(f.SHA256, c.peer)
	defer lockCopyPart(path)()
	have, byteRange := copyPartSize(path), ""
	if !c.partFits(copyFileSize(f) - have) {
		_ = os.Remove(path)
		return false, errCopyNoFit
	}
	if have > 0 {
		byteRange = fmt.Sprintf("bytes=%d-", have)
	}
	resp, err := c.get(ctx, "/copy/v2/sync/file/"+f.SHA256, byteRange)
	if err != nil {
		return false, err
	}
	defer resp.Body.Close()
	switch resp.StatusCode {
	case http.StatusPartialContent:
		if !strings.HasPrefix(resp.Header.Get("Content-Range"), fmt.Sprintf("bytes %d-", have)) {
			_ = os.Remove(path)
			return false, copyErr("range")
		}
	case http.StatusOK:
		_ = os.Remove(path) // the whole file, from its first byte
	case http.StatusRequestedRangeNotSatisfiable:
		// The part is as long as the file: only its end was missed.
	case http.StatusNotFound:
		_ = os.Remove(path)
		return false, nil
	default:
		return false, statusError(resp.StatusCode)
	}
	if resp.StatusCode != http.StatusRequestedRangeNotSatisfiable {
		// What A really sends, whatever its list said.
		if !c.partFits(resp.ContentLength) {
			_ = os.Remove(path)
			return false, errCopyNoFit
		}
		if _, err := addToCopyPart(path, resp.Body); err != nil {
			if partWriteFailed(err) {
				_ = os.Remove(path)
				if !c.partFits(0) {
					return false, errCopyNoFit
				}
			}
			return false, cutError(ctx, err)
		}
	}
	if err := ctx.Err(); err != nil { // switched off with the last byte: the part waits
		return false, err
	}
	// It may have been deleted while it came.
	if deleted, err = copyRemovalsRead(); err != nil {
		return false, err // its part waits
	}
	if copyIsDeleted(deleted, f.SHA256, f.Pubkey, f.CreatedAt) || copyIsRemovedHere(f.SHA256) {
		return false, os.Remove(path)
	}
	wasHere := copyBlobFile(f.SHA256) != ""
	ok, err := finishCopyPart(path, f.SHA256)
	if err != nil || !ok {
		return false, err
	}
	// Its record, only now that the file is here.
	return settleCopyFile(ctx, f, wasHere)
}

// errCopyNotTaken: the other device wants no (more) files now. Not a
// failure: the round is good, and the next one asks again.
var errCopyNotTaken = errors.New("files not taken")

// copySendRound: what one round of sendFiles left out.
type copySendRound struct {
	// again: a file was skipped that a later round may still bring over, so
	// this round is not marked as having sent everything.
	again bool
	// tooBig: the fewest bytes A had no space for (0 = none). A file with as
	// many to go is not tried this round.
	tooBig int64
}

// sendFiles hands A the own files it lacks. Its mark moves only when A took
// everything it was offered.
func (c *copyClient) sendFiles(ctx context.Context) (int, error) {
	if !copyFilesGive.Load() {
		return 0, nil
	}
	started := time.Now().Unix()
	since := int64(0)
	if last := copySyncedAt(c.peer + copySyncSentMark); last > 0 {
		since = last - int64(copySyncOverlap/time.Second)
	}
	since, all := filesSince(c.peer+copySyncAllSentMark, since)
	n := 0
	var round copySendRound
	until, after := int64(0), ""
	for {
		files, more, err := copyOwnFilesSince(ctx, since, until, after)
		if err != nil {
			return n, err
		}
		for start := 0; start < len(files); start += copyWantMax {
			sent, err := c.sendBatch(ctx, files[start:min(start+copyWantMax, len(files))], &round)
			n += sent
			if errors.Is(err, errCopyNotTaken) {
				return n, nil
			}
			if err != nil {
				return n, err
			}
		}
		if !more || len(files) == 0 {
			break
		}
		last := files[len(files)-1]
		until, after = last.CreatedAt, last.SHA256
	}
	if round.again {
		return n, nil
	}
	markCopySynced(c.peer+copySyncSentMark, started)
	if all {
		markCopySynced(c.peer+copySyncAllSentMark, started)
	}
	return n, nil
}

func (c *copyClient) sendBatch(ctx context.Context, files []copyFile, round *copySendRound) (int, error) {
	body, _ := json.Marshal(map[string]any{"files": files})
	resp, err := c.do(ctx, http.MethodPost, "/copy/v2/sync/files/want", map[string]string{"Content-Type": "application/json"}, body)
	if err != nil {
		return 0, err
	}
	var answer copyWantAnswer
	err = json.NewDecoder(io.LimitReader(resp.Body, 1<<20)).Decode(&answer)
	resp.Body.Close()
	switch {
	case resp.StatusCode == http.StatusNotFound:
		return 0, errCopyNotTaken // from before files went both ways
	case resp.StatusCode != http.StatusOK:
		return 0, statusError(resp.StatusCode)
	case err != nil:
		return 0, err
	case !answer.Take:
		return 0, errCopyNotTaken
	}
	byHash := map[string]copyFile{}
	for _, f := range files {
		byHash[f.SHA256] = f
	}
	n := 0
	for _, want := range answer.Want {
		f, ok := byHash[want.SHA256]
		if !ok {
			continue // only what was offered
		}
		sent, err := c.sendFile(ctx, f, want.Have, round)
		if err != nil {
			return n, err
		}
		if sent {
			n++
		}
	}
	return n, nil
}

// sendFile sends f from byte have on, in pieces. False when it is gone here,
// arrived damaged or does not fit on A; the rest of the files still go.
func (c *copyClient) sendFile(ctx context.Context, f copyFile, have int64, round *copySendRound) (bool, error) {
	path := copyBlobFile(f.SHA256)
	if path == "" {
		return false, nil
	}
	file, err := os.Open(path)
	if err != nil {
		return false, nil
	}
	defer file.Close()
	st, err := file.Stat()
	if err != nil {
		return false, nil
	}
	if at, ok := copyDamagedHere.Load(f.SHA256); ok && at == st.ModTime() {
		return false, nil
	}
	size := st.Size()
	buf := make([]byte, copyPutMax)
	conflicts := 0
	for {
		// Each piece: switched off, removed from My Devices or deleted since.
		if !copyFilesGive.Load() || copyPeerRemoved(c.peer) {
			return false, errCopyNotTaken
		}
		deleted, err := copyDeletedAt()
		if err != nil {
			return false, err
		}
		if copyIsDeleted(deleted, f.SHA256, f.Pubkey, f.CreatedAt) {
			return false, nil
		}
		if have < 0 || have > size {
			return false, nil
		}
		if round.tooBig > 0 && size-have >= round.tooBig {
			round.again = true
			return false, nil
		}
		n, err := file.ReadAt(buf[:min(copyPutMax, size-have)], have)
		if err != nil && !errors.Is(err, io.EOF) {
			return false, nil
		}
		q := url.Values{"offset": {strconv.FormatInt(have, 10)}, "size": {strconv.FormatInt(size, 10)}, "pubkey": {f.Pubkey},
			"type": {f.Type}, "created_at": {strconv.FormatInt(f.CreatedAt, 10)}}
		resp, err := c.do(ctx, http.MethodPut, "/copy/v2/sync/file/"+f.SHA256+"?"+q.Encode(), map[string]string{"Content-Type": "application/octet-stream"}, buf[:n])
		if err != nil {
			return false, err
		}
		var answer copyPutAnswer
		err = json.NewDecoder(io.LimitReader(resp.Body, 4096)).Decode(&answer)
		resp.Body.Close()
		switch resp.StatusCode {
		case http.StatusOK:
			if err != nil {
				return false, err
			}
			if answer.Done {
				return true, nil
			}
			if answer.Have <= have {
				return false, errors.New("sent file did not grow")
			}
			have = answer.Have
		case http.StatusConflict:
			// It holds more or less than we thought (a lost answer).
			if conflicts++; err != nil || conflicts > 3 {
				return false, statusError(resp.StatusCode)
			}
			have = answer.Have
		case http.StatusUnprocessableEntity:
			// Damaged on the way: the next round tries again. Damaged on this
			// device: it would only fail again, so it holds nothing back.
			damagedHere := !copyFileIntact(file, f.SHA256)
			if damagedHere {
				copyDamagedHere.Store(f.SHA256, st.ModTime())
			}
			slog.Warn("copy: sent file arrived damaged", "sha256", f.SHA256, "damaged_here", damagedHere)
			round.again = round.again || !damagedHere
			return false, nil
		case http.StatusInsufficientStorage:
			round.tooBig, round.again = max(size-have, 1), true
			return false, nil
		case http.StatusForbidden:
			return false, errCopyNotTaken
		default:
			return false, statusError(resp.StatusCode)
		}
	}
}

// copyDamagedHere: hash -> modification time of this device's files that no
// longer match it. Not sent again until the file is written anew (or the app
// starts again).
var copyDamagedHere sync.Map

// copyFileIntact: whether file still hashes to sha.
func copyFileIntact(file io.ReadSeeker, sha string) bool {
	if _, err := file.Seek(0, io.SeekStart); err != nil {
		return false
	}
	h := sha256.New()
	_, err := io.Copy(h, file)
	return err == nil && hex.EncodeToString(h.Sum(nil)) == sha
}
