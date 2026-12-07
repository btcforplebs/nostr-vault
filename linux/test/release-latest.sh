#!/bin/sh
# Checks linux/release.sh with a stand-in gh: every create and edit says --latest=false, Android tags are refused,
# and publish fails when the repo's Latest isn't an Android release.
set -eu
cd "$(dirname "$0")/.."
t=$(mktemp -d)
trap 'rm -rf "$t"' EXIT
mkdir "$t/bin" "$t/files"
: > "$t/files/nostr-vault-3.3.3_p8441-r0.x86_64.apk"
echo notes > "$t/notes.md"
cat > "$t/bin/gh" <<'EOF'
#!/bin/sh
echo "$*" >> "$GH_LOG"
[ "$1" = api ] && echo "$GH_LATEST"
exit 0
EOF
chmod +x "$t/bin/gh"
export PATH="$t/bin:$PATH" GH_LOG="$t/log" GH_LATEST=v3.3.3-b147
sha=058f15505aaaaaaaaaaaaaaaaaaaaaaaaaaaaaaa

fail() { echo "release-latest: $*" >&2; exit 1; }

sh release.sh draft v3.3.3-linux "$sha" "$t/files" "$t/notes.md" >/dev/null
grep -q -- '^release create v3.3.3-linux .* --draft --latest=false --target '"$sha" "$t/log" || fail "draft not --latest=false: $(cat "$t/log")"
sh release.sh draft v3.3.4-linux-beta.1 "$sha" "$t/files" "$t/notes.md" --prerelease >/dev/null
grep -q -- '--latest=false .*--prerelease$' "$t/log" || fail "beta draft: $(cat "$t/log")"

sh release.sh publish v3.3.3-linux >/dev/null
grep -q -- '^release edit v3.3.3-linux .*--draft=false --latest=false$' "$t/log" || fail "publish not --latest=false: $(cat "$t/log")"
grep -c -- '--latest' "$t/log" | grep -qx 3 || fail "a gh call without --latest=false"
grep -- '--latest' "$t/log" | grep -qv -- '--latest=false' && fail "a gh call marks Latest"

if sh release.sh draft v3.3.3-b147 "$sha" "$t/files" "$t/notes.md" 2>/dev/null; then fail "took an Android tag"; fi
if sh release.sh draft v3.3.3-linux 058f155 "$t/files" "$t/notes.md" 2>/dev/null; then fail "took a short sha"; fi
if GH_LATEST=v3.3.3-linux sh release.sh publish v3.3.3-linux 2>/dev/null; then fail "publish passed with Linux as Latest"; fi
echo "release-latest: ok"
