# Signing a Linux release

A vault shows an update only when the release has a `nostr-vault-linux.signed.json`, signed by our release key. This
tool makes that file. The key stays in your signer app (bunker): the tool asks it for one signature and never sees the
key.

You need Go, and `gh` signed in for the last step.

## Steps

1. Publish the release.
2. Have two files ready:
   - `SHA256SUMS` **from the build**. Don't download it from the release: it is there to catch a file that was swapped
     on the release page.
   - A short text file with what's new. Owners read it on the Update page as plain text.
3. In your signer, open the release key and make a **new** bunker link. Leave it on "ask me every time".
4. From `haven-go`:

   ```sh
   go run ./cmd/linux-release-sign sign -tag v3.5.4-linux -key npub1... -sums SHA256SUMS -notes notes.txt -without image -out ~/Desktop
   ```

   Keep `-without image` for the first signed release (see "The Docker image" below). The tool downloads every package
   (about 400 MB, nothing is kept), compares each one with `SHA256SUMS`, and shows the list.
5. Read the list. If it is right, paste the bunker link. It isn't shown.
6. Your signer asks to connect, then to sign one event of kind 30078. Check that its id is the one on the screen, if
   your signer shows ids, and approve.
7. The file is now on your Desktop, and nothing is online. To publish it:

   ```sh
   go run ./cmd/linux-release-sign upload -tag v3.5.4-linux -key npub1... -out ~/Desktop
   ```

   `check` instead of `upload` does the same checks and uploads nothing. Run it once after the upload too.
8. Remove the connection in your signer.

If anything is wrong, it says what, and writes no file. Then nothing has changed, and you can start again with a new
link. On a line with **STOP**, don't sign: a published file is not the one that was built.

## Good to know

- Never put the link or a key in the command itself. The tool refuses it, but it is in your shell's history by then.
- The tool stores no link and no key. Its own key for talking to the signer is new each time.
- A release without some packages: `-without flatpak,alpine`. The names are `deb`, `rpm`, `arch`, `alpine`, `flatpak`
  and `image`.
- **Changed packages always need a new version number.** A signed file stays valid for its tag for good, so whoever
  controls the release page could put an older one back, with its packages.
- It never replaces a signed file. To correct only the notes, delete the old file from the release by hand and sign
  again.
- Only `vX.Y.Z-linux` releases: vaults ignore betas.
- It can't tell whether the build itself was good. It proves the published packages are the ones in `SHA256SUMS`.

## The Docker image

The first signed release leaves the image out, with `-without image`. The image is built on GitHub, so only GitHub
vouches for its digest, and vaults in Docker don't look for updates yet. Before an image is ever signed, compare it with
a build of our own. Only then leave `-without image` away, and first wait until the image build has written its line
into the release notes.
