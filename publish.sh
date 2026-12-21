#!/usr/bin/env bash
# Publish study notes to GitHub Pages, encrypted.
#
# Each topic's readable HTML stays on this laptop. This script encrypts it with StatiCrypt
# (AES-256, with a password you type) and commits ONLY the encrypted copy, as <slug>/index.html,
# plus a plain home page listing the topics.
#
#   ./publish.sh              publish every topic whose source changed
#   ./publish.sh redis        publish just that topic
#   ./publish.sh --all        re-publish every topic even if unchanged
#   PUBLISH_DRY_RUN=1 ./publish.sh   write files into this folder, but don't commit or push
#
# Local settings (never pushed), in ~/.config/study-notes/:
#   topics           slug | Display name | path to source HTML   (one topic per line)
#   .staticrypt.json the salt; keeping it means "Remember me" survives updates
#   .publish-check   a salted hash of the password, so a typo can't silently change it
#   hashes           last published source hash per topic (to skip unchanged topics)
set -euo pipefail

SITE="$(cd "$(dirname "$0")" && pwd)"
CONF="${STUDY_NOTES_CONFIG:-$HOME/.config/study-notes}"
TOPICS="$CONF/topics"; SALT="$CONF/.staticrypt.json"; CHECK="$CONF/.publish-check"; HASHES="$CONF/hashes"
STATICRYPT="staticrypt@3.5.4"
PAGES_URL="https://fadhil-vonnue.github.io/Study-Notes"

[ -f "$TOPICS" ] || { echo "No topics list at $TOPICS"; exit 1; }
touch "$HASHES"

ALL=""; ONLY=""
for a in "$@"; do case "$a" in --all) ALL=1 ;; -*) echo "Unknown option $a"; exit 1 ;; *) ONLY="$a" ;; esac; done

# --- read topics -------------------------------------------------------------------------
SLUGS=(); NAMES=(); SRCS=()
while IFS='|' read -r slug name src; do
  slug="$(echo "$slug" | xargs)"; [ -z "$slug" ] || [ "${slug:0:1}" = "#" ] && continue
  name="$(echo "$name" | xargs)"; src="$(echo "$src" | xargs)"; src="${src/#\~/$HOME}"
  [[ "$slug" =~ ^[a-z0-9-]+$ ]] || { echo "Bad slug '$slug' (use a-z, 0-9, -)"; exit 1; }
  SLUGS+=("$slug"); NAMES+=("$name"); SRCS+=("$src")
done < "$TOPICS"
[ -z "$ONLY" ] || printf '%s\n' "${SLUGS[@]}" | grep -qx "$ONLY" || { echo "No topic '$ONLY' in $TOPICS"; exit 1; }

# --- work out what needs publishing ------------------------------------------------------
TODO=()
for i in "${!SLUGS[@]}"; do
  s="${SLUGS[$i]}"; [ -n "$ONLY" ] && [ "$s" != "$ONLY" ] && continue
  [ -f "${SRCS[$i]}" ] || { echo "Source for '$s' not found: ${SRCS[$i]}"; exit 1; }
  h="$(sha256sum "${SRCS[$i]}" | cut -d' ' -f1)"
  if [ -n "$ALL" ] || [ -n "$ONLY" ] || [ ! -f "$SITE/$s/index.html" ] || ! grep -qx "$s $h" "$HASHES"; then TODO+=("$i"); fi
done
if [ ${#TODO[@]} -eq 0 ]; then echo "Nothing changed since the last publish."; exit 0; fi

# --- password ----------------------------------------------------------------------------
hash_pw() { python3 -c 'import sys,hashlib;print(hashlib.pbkdf2_hmac("sha256",sys.stdin.read().encode(),b"study-notes-publish-check",200000).hex())'; }
if [ -z "${STATICRYPT_PASSWORD:-}" ]; then read -rsp "Password: " STATICRYPT_PASSWORD; echo; fi
[ -n "$STATICRYPT_PASSWORD" ] || { echo "Empty password"; exit 1; }
if [ -f "$CHECK" ]; then
  if [ "$(printf %s "$STATICRYPT_PASSWORD" | hash_pw)" != "$(cat "$CHECK")" ]; then
    echo "That's not the password used before. Nothing published."
    echo "(To change it on purpose: delete $CHECK and $SALT, then run ./publish.sh --all)"
    exit 1
  fi
else
  [ "${#STATICRYPT_PASSWORD}" -ge 16 ] || { echo "Use a longer password (16+ characters, e.g. 4-5 random words)."; exit 1; }
  read -rsp "Repeat password: " again; echo
  [ "$again" = "$STATICRYPT_PASSWORD" ] || { echo "Passwords don't match"; exit 1; }
fi
export STATICRYPT_PASSWORD

# --- encrypt each topic ------------------------------------------------------------------
TMP="$(mktemp -d)"; trap 'rm -rf "$TMP"' EXIT
DONE=()
for i in "${TODO[@]}"; do
  s="${SLUGS[$i]}"; src="${SRCS[$i]}"
  mkdir -p "$TMP/$s"; cp "$src" "$TMP/$s/index.html"
  [ ! -f "$SALT" ] || cp "$SALT" "$TMP/$s/.staticrypt.json"   # StatiCrypt only reads a relative config path
  (cd "$TMP/$s" && npx --yes "$STATICRYPT" index.html -d out --short --remember 30 \
      --template-title "Study notes" --template-instructions "Enter the password to open." \
      --template-color-primary "#c81e1e" --template-color-secondary "#f3f1ec" >/dev/null)
  [ -f "$SALT" ] || cp "$TMP/$s/.staticrypt.json" "$SALT"
  # Safety net: no sentence of the source may appear readable in the encrypted output.
  python3 - "$src" "$TMP/$s/out/index.html" <<'PY' || { echo "Refusing to publish '$s': readable text found in the output."; exit 1; }
import sys, re, html
src, out = (open(p, encoding="utf-8").read() for p in sys.argv[1:3])
body = re.sub(r"(?s)<(script|style|svg)\b.*?</\1>", " ", src)
text = html.unescape(re.sub(r"<[^>]+>", "\n", body))
title = re.search(r"(?is)<title>(.*?)</title>", src)
chunks = {c.strip() for c in re.split(r"[\n.]", text) if len(c.strip()) >= 30}
if title and len(title.group(1).strip()) >= 6: chunks.add(title.group(1).strip())
if not chunks or "staticrypt" not in out.lower(): sys.exit(1)
sys.exit(1 if any(c in out for c in chunks) else 0)
PY
  mkdir -p "$SITE/$s"; cp "$TMP/$s/out/index.html" "$SITE/$s/index.html"
  DONE+=("$i")
done

# --- plain home page listing the topics (names only, no content) -------------------------
{
  cat <<'EOF'
<!doctype html>
<html lang="en"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width, initial-scale=1">
<meta name="robots" content="noindex, nofollow"><title>Study notes</title>
<style>
:root{--bg:#fbfaf7;--text:#1d1d1b;--line:#e3e0d8;--red:#c81e1e;--card:#fff}
@media (prefers-color-scheme:dark){:root{--bg:#15140f;--text:#ecebe6;--line:#34322b;--red:#ff6b6b;--card:#1d1c17}}
body{margin:0;background:var(--bg);color:var(--text);font:17px/1.6 ui-sans-serif,system-ui,-apple-system,"Segoe UI",Roboto,sans-serif}
main{max-width:560px;margin:0 auto;padding:40px 16px}
h1{font-size:26px;margin:0 0 20px;border-bottom:2px solid var(--text);padding-bottom:8px}
a{display:block;background:var(--card);border:1.5px solid var(--text);border-radius:10px;padding:14px 16px;margin:10px 0;color:var(--text);text-decoration:none;font-weight:650}
a:hover{border-color:var(--red);color:var(--red)}
</style></head><body><main><h1>Study notes</h1>
EOF
  for i in "${!SLUGS[@]}"; do
    s="${SLUGS[$i]}"; [ -f "$SITE/$s/index.html" ] || continue
    n="$(printf %s "${NAMES[$i]}" | sed 's/&/\&amp;/g;s/</\&lt;/g;s/>/\&gt;/g')"
    printf '<a href="%s/">%s</a>\n' "$s" "$n"
  done
  echo '</main></body></html>'
} > "$SITE/index.html"
[ -f "$SITE/.nojekyll" ] || : > "$SITE/.nojekyll"

names="$(for i in "${DONE[@]}"; do printf '%s ' "${SLUGS[$i]}"; done)"
if [ -n "${PUBLISH_DRY_RUN:-}" ]; then echo "Dry run: encrypted ${names}into $SITE (not committed)."; exit 0; fi

# --- remember what was published (only for real publishes) ---------------------------------------------------------
[ -f "$CHECK" ] || printf %s "$STATICRYPT_PASSWORD" | hash_pw > "$CHECK"
for i in "${DONE[@]}"; do
  s="${SLUGS[$i]}"; h="$(sha256sum "${SRCS[$i]}" | cut -d' ' -f1)"
  { grep -v "^$s " "$HASHES" || true; echo "$s $h"; } > "$HASHES.new" && mv "$HASHES.new" "$HASHES"
done


cd "$SITE"
git add index.html .nojekyll publish.sh
for i in "${DONE[@]}"; do git add "${SLUGS[$i]}/index.html"; done
if git diff --cached --quiet; then echo "Nothing changed."; exit 0; fi
git commit -qm "Update notes: ${names% }"
git push -q origin HEAD
echo "Published ${names% }. Live in about a minute: $PAGES_URL/"
