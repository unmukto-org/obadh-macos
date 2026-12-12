#!/usr/bin/env bash
# Fetch the engine's model files into Resources/ObadhModels/engine, the directory
# the input method opens with obadh_model_open. models.lock pins each file to a
# Hugging Face commit and a SHA-256; it is the engine's own lock, copied from the
# linked obadh_engine crate by scripts/build-rust-xcframework.sh. Files already
# present with the right hash are kept, so a build that has them makes no request.
#
# Only the files the Mac uses are fetched (BUNDLED below). bn_emoji.bin is left
# out: word emoji come to macOS after engine 1.0 (emoji-1.0.md, decision D).
#
# Usage: scripts/fetch-models.sh [--check]
#   --check  verify only; exit 1 if a file is missing or does not match.
set -euo pipefail

ROOT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
LOCK="$ROOT_DIR/models.lock"
DEST="$ROOT_DIR/Resources/ObadhModels/engine"
# The lexicon (required), the loanwords and the transliteration channel (the
# candidates), the ranker (their order) and obadh-lm (the ranker's context inputs:
# a ranker is used only with the obadh-lm it was trained on).
BUNDLED="bn.fst en_bn_loanwords.fst translit.bin ranker.obrank obadh-lm.obnlm"
check_only=0
[ "${1:-}" = "--check" ] && check_only=1

sha256_of() { shasum -a 256 "$1" | cut -d' ' -f1; }

url_of() {  # hf:OWNER/REPO@REVISION/PATH -> resolve URL
  local src=${1#hf:}
  local repo=${src%%@*} rest=${src#*@}
  local rev=${rest%%/*} path=${rest#*/}
  echo "https://huggingface.co/${repo}/resolve/${rev}/${path}"
}

is_bundled() {
  local name
  for name in $BUNDLED; do [ "$name" = "$1" ] && return 0; done
  return 1
}

mkdir -p "$DEST" "$ROOT_DIR/build"
# Targets that bundle the models build in parallel; one fetch at a time.
LOCK_DIR="$ROOT_DIR/build/fetch-models.lock"
locked=0
for _ in $(seq 1 600); do
  if mkdir "$LOCK_DIR" 2>/dev/null; then locked=1; break; fi
  sleep 0.5
done
[ "$locked" = 1 ] || { echo "error: $LOCK_DIR is held; remove it if no fetch is running" >&2; exit 1; }
trap 'rmdir "$LOCK_DIR" 2>/dev/null || true' EXIT

status=0
found=""
while read -r name source sha bytes; do
  case "$name" in ''|'#'*) continue ;; esac
  is_bundled "$name" || continue
  found="$found $name"
  out="$DEST/$name"
  if [ -f "$out" ] && [ "$(sha256_of "$out")" = "$sha" ]; then
    continue
  fi
  case "$source" in
    hf:*) ;;
    *) echo "error: $name has no Hugging Face source in models.lock" >&2; status=1; continue ;;
  esac
  if [ "$check_only" = 1 ]; then
    echo "error: $name is missing or does not match models.lock (run scripts/fetch-models.sh)" >&2
    status=1
    continue
  fi
  echo "fetching $name ($bytes bytes)"
  tmp="$out.part"
  rm -f "$tmp"
  curl -fsSL --retry 3 -o "$tmp" "$(url_of "$source")"
  got=$(sha256_of "$tmp")
  if [ "$got" != "$sha" ]; then
    rm -f "$tmp"
    echo "error: SHA-256 mismatch for $name: expected $sha, got $got" >&2
    exit 1
  fi
  mv "$tmp" "$out"
done < "$LOCK"

for name in $BUNDLED; do
  case " $found " in
    *" $name "*) ;;
    *) echo "error: $name is not in models.lock" >&2; status=1 ;;
  esac
done

# Only the bundled files: obadh_model_open reads fixed names, and a stray file
# would ship in the app.
for path in "$DEST"/* "$DEST"/.[!.]*; do
  [ -e "$path" ] || continue
  base=$(basename "$path")
  is_bundled "$base" && continue
  if [ "$check_only" = 1 ]; then
    echo "error: $base in $DEST is not a bundled model file" >&2; status=1
  else
    rm -rf "$path"
  fi
done
exit $status
