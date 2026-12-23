#!/usr/bin/env bash
# Keeps new animation code going through the motion engine.
#
# scripts/motion-allowlist.txt records how many lines in each file start an
# animation by themselves. This check fails when:
#   1. a file has more of them than its listed count, or is not listed and has any;
#   2. a file has fewer than its listed count (record it, so it can't creep back);
#   3. a group's total is higher than in the base branch's list.
# So the list can only shrink, and moving code from one file to another is fine.
#
# Usage: scripts/check-motion.sh [base-ref]   (default: origin/master)
#        scripts/check-motion.sh --update     rewrite the list from the code
#
# Groups: apple, apple-entrances (views that slide or zoom in), android, web.
# The engine's own files (is_engine below) are not counted. Comments and lines
# that turn animation off (`animation: none`, `withAnimation(nil)`) are skipped.
# It reads text, one line at a time: a line with two animations counts once.
set -euo pipefail
export LC_ALL=C

cd "$(git rev-parse --show-toplevel)"
list="scripts/motion-allowlist.txt"
tmp="$(mktemp -d)"
trap 'rm -rf "$tmp"' EXIT

# Prints "group count path" for every file that starts an animation. New files
# count before they are committed.
scan() {
  git ls-files -z -co --exclude-standard -- \
      'HavenApp/*.swift' 'NostrVault/app/src/main/*.kt' \
      'web-vault/*.css' 'web-vault/*.js' 'web-vault/*.jsx' 'web-vault/*.mjs' 'web-vault/*.html' \
      'web-relay/*.css' 'web-relay/*.js' 'web-relay/*.jsx' 'web-relay/*.mjs' 'web-relay/*.html' |
  while IFS= read -r -d '' f; do if [ -f "$f" ]; then printf '%s\0' "$f"; fi; done |
  xargs -0 awk '
    function is_engine(f) {
      return f == "HavenApp/HavenApp/Services/Motion.swift" ||
             f == "HavenApp/HavenApp/Services/MotionStage.swift" ||
             f == "NostrVault/app/src/main/java/com/nostrvault/ui/theme/Animation.kt" ||
             f == "NostrVault/app/src/main/java/com/nostrvault/ui/theme/MotionStage.kt" ||
             f == "web-vault/src/components/motion.js"
    }
    function group_of(f) {
      if (is_engine(f)) return ""
      if (f ~ /\.swift$/) return f ~ /Tests\// ? "" : "apple"
      if (f ~ /\.kt$/) return "android"
      if (f ~ /\/(test|tools|vendor|dist|node_modules)\// || f ~ /\.min\.js$/ || f ~ /\/wasm_exec\.js$/) return ""
      return "web"
    }
    BEGIN {
      starts["apple"] = "withAnimation|\\.animation\\(|\\.phaseAnimator|\\.keyframeAnimator|\\.repeatForever|\\.symbolEffect\\(" \
        "|TimelineView\\(\\.animation|Transaction\\(animation|CADisplayLink\\(|CATransition|CA(Basic|Spring|Keyframe)Animation" \
        "|UIView\\.(animate|transition)|UIViewPropertyAnimator|NSAnimationContext|\\.animator\\(\\)" \
        "|(setContentOffset|scrollRectToVisible)\\(.*animated: true"
      starts["android"] = "animate[A-Z][A-Za-z]*AsState|AnimatedVisibility\\(|AnimatedContent\\(|Crossfade\\(" \
        "|animateContentSize|animateItem\\(|\\.animate(To|Decay|Scroll[A-Za-z]*)\\(|rememberInfiniteTransition|updateTransition\\(" \
        "|(enter|exit|popEnter|popExit)Transition =|withFrame(Nanos|Millis) *[{] *[a-z]|(Value|Object)Animator"
      starts["web"] = "(transition|animation): |(transition|animation):[^ ]|@keyframes|scroll-behavior: *smooth" \
        "|behavior:.*smooth|\\.animate\\(|requestAnimationFrame|startViewTransition"
      entrance = "\\.move\\(edge:|\\.push\\(from:|\\.scale\\(scale:|\\.transition\\(\\.(slide|scale|offset)" \
        "|with: \\.(slide|scale|offset)|(insertion|removal): \\.(slide|scale|offset)"
    }
    FNR == 1 { group = group_of(FILENAME); in_comment = 0 }
    group == "" { next }
    {
      line = $0
      if (in_comment) {
        if (!match(line, /\*\/|-->/)) next
        line = substr(line, RSTART + RLENGTH); in_comment = 0
      }
      sub(/^[ \t]+/, "", line)
      # A comment that opens the line. `/*` further in may be a string ("image/*").
      if (line ~ /^([{]?\/\*|<!--)/) {
        if (!match(line, /\*\/|-->/)) { in_comment = 1; next }
        line = substr(line, RSTART + RLENGTH)
      }
      sub(/^\/\/.*/, "", line)
      sub(/[ \t]\/\/.*/, "", line)
      if (line == "" || line ~ /^import /) next
      if (group == "web") gsub(/(transition|animation): *none/, "", line)
      if (group == "apple") gsub(/withAnimation\(nil\)|\.animation\(nil[,)]/, "", line)
      if (line ~ starts[group]) n[group " " FILENAME]++
      if (group == "apple" && line ~ entrance) n["apple-entrances " FILENAME]++
    }
    END {
      for (key in n) { cut = index(key, " "); print substr(key, 1, cut - 1), n[key], substr(key, cut + 1) }
    }' | sort -t ' ' -k1,1 -k3
}

rows() { grep -vE '^(#|$)' || true; }

# "group total files" for each group in a list on stdin.
totals() {
  awk 'BEGIN { split("apple apple-entrances android web", g) }
       { n[$1] += $2; files[$1]++ }
       END { for (i = 1; i <= 4; i++) print g[i], n[g[i]] + 0, files[g[i]] + 0 }'
}

scan > "$tmp/now"

if [ "${1:-}" = "--update" ]; then
  {
    echo "# Lines that start an animation outside the motion engine: group, count, file."
    echo "# Checked by scripts/check-motion.sh. Rewrite with: scripts/check-motion.sh --update"
    echo "# Counts may only go down. New animation goes through the engine instead."
    cat "$tmp/now"
  } > "$list"
  echo "Wrote $list:"
  totals < "$tmp/now" | while read -r group count files; do echo "  $group: $count lines in $files files"; done
  exit 0
fi

base="${1:-origin/master}"
base_commit="$(git merge-base "$base" HEAD)"
fail=0

if [ ! -f "$list" ]; then
  echo "::error::$list is missing. Restore it from the base branch."
  exit 1
fi
rows < "$list" > "$tmp/listed"

# Rules 1 and 2: every file has exactly its listed count.
awk '
  { key = $1 " " substr($0, length($1) + length($2) + 3) }
  FILENAME == ARGV[1] { listed[key] = $2; next }
  { now[key] = $2; if ($2 > listed[key] + 0) print "more", listed[key] + 0, $2, key }
  END { for (key in listed) if (now[key] + 0 < listed[key]) print "fewer", listed[key], now[key] + 0, key }
' "$tmp/listed" "$tmp/now" | sort -t ' ' -k4 > "$tmp/diff"

while read -r change was now group file; do
  what="lines that start an animation"
  how="Use the motion engine (Motion / MotionStage) instead of animating here."
  if [ "$group" = "apple-entrances" ]; then
    what="lines where a view slides or zooms in"
    how="Use an entrance from the motion engine, so Reduce Motion is handled."
  fi
  if [ "$change" = more ]; then
    echo "::error file=$file::$file has $now $what, and $was allowed. $how If the code only moved here from another file, run scripts/check-motion.sh --update."
  else
    echo "::error file=$file::$file now has $now $what, and the list still says $was. Record it: run scripts/check-motion.sh --update and commit $list."
  fi
  fail=1
done < "$tmp/diff"

if [ "$fail" -eq 0 ] && ! cmp -s "$tmp/listed" "$tmp/now"; then
  echo "::error file=$list::$list has repeated or out-of-order lines. Run scripts/check-motion.sh --update."
  fail=1
fi

# Rule 3: no group's total goes up.
totals < "$tmp/listed" > "$tmp/totals"
if git cat-file -e "$base_commit:$list" 2>/dev/null; then
  git show "$base_commit:$list" | rows | totals > "$tmp/base-totals"
  while read -r group count files; do
    before="$(awk -v g="$group" '$1 == g { print $2 }' "$tmp/base-totals")"
    if [ "$count" -gt "$before" ]; then
      echo "::error file=$list::The $group total went up from $before to $count. The list can only shrink: use the motion engine for the new animation."
      fail=1
    fi
  done < "$tmp/totals"
else
  echo "No $list on the base branch yet, so totals are not compared."
fi

while read -r group count files; do echo "$group: $count lines in $files files"; done < "$tmp/totals"
if [ "$fail" -eq 0 ]; then echo "Motion OK."; fi
exit "$fail"
