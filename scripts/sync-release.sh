#!/usr/bin/env bash
# Sync TinyASR and its model assets to the latest upstream revisions.
set -euo pipefail

cd "$(git rev-parse --show-toplevel)"

file=nix/package.nix
repo=dkaraush/tinyasr
branch=$(gh api "repos/$repo" --jq .default_branch)
commit=$(gh api "repos/$repo/commits/$branch")
rev=$(jq -er .sha <<<"$commit")
version_date=$(jq -er '.commit.committer.date[0:10]' <<<"$commit")
version="0-unstable-$version_date"
source_url="https://github.com/$repo/archive/$rev.tar.gz"
source_store=$(nix store prefetch-file --unpack --json "$source_url" | jq -er .storePath)
source_root="$source_store"
if [[ ! -f "$source_root/Cargo.toml" ]]; then
  source_root=$(find "$source_store" -mindepth 1 -maxdepth 1 -type d \
    -exec test -f '{}/Cargo.toml' \; -print -quit)
fi
if [[ -z "$source_root" ]]; then
  echo "could not find the unpacked GitHub source root" >&2
  exit 1
fi
sparse_source=$(mktemp -d)
cleanup() {
  chmod -R u+w "$sparse_source" 2>/dev/null || true
  rm -rf "$sparse_source"
}
trap cleanup EXIT
for path in Cargo.toml include src LICENSE; do
  if [[ ! -e "$source_root/$path" ]]; then
    echo "missing upstream source path: $source_root/$path" >&2
    exit 1
  fi
  cp -a "$source_root/$path" "$sparse_source/$path"
done
source_hash=$(nix hash path --sri "$sparse_source")

model_hash() {
  local name=$1
  nix store prefetch-file --json \
    "https://huggingface.co/TelegramMessenger/TinyASR/resolve/main/models/$name?download=true" |
    jq -er .hash
}

lock_file=nix/Cargo.lock
if lock_content=$(gh api "repos/$repo/contents/Cargo.lock?ref=$rev" --jq .content 2>/dev/null); then
  printf '%s' "$lock_content" | base64 --decode > "$lock_file"
else
  cat > "$lock_file" <<'EOF'
version = 4

[[package]]
name = "tinyasr"
version = "0.1.0"
EOF
fi

python3 - "$file" "$version" "$rev" "$source_hash" \
  "$(model_hash en-es-it-pt.tzf.gz)" "$(model_hash vi.tzf.gz)" \
  "$(model_hash silero_vad.onnx.gz)" "$(model_hash tinylid.bin.gz)" <<'PY'
from pathlib import Path
import re
import sys

path, version, rev, source_hash, en_hash, vi_hash, vad_hash, lid_hash = sys.argv[1:]
text = Path(path).read_text()
text = re.sub(r'(version = ")[^"]+(";)', rf'\g<1>{version}\g<2>', text, count=1)
text = re.sub(r'(rev = ")[^"]+(";)', rf'\g<1>{rev}\g<2>', text, count=1)
text = re.sub(r'(hash = ")[^"]+(";)', rf'\g<1>{source_hash}\g<2>', text, count=1)
for name, digest in {
    'en-es-it-pt.tzf.gz': en_hash,
    'vi.tzf.gz': vi_hash,
    'silero_vad.onnx.gz': vad_hash,
    'tinylid.bin.gz': lid_hash,
}.items():
    marker = f'name = "{name}";'
    before, found, after = text.partition(marker)
    if not found:
        raise SystemExit(f'model not found: {name}')
    prefix, old_hash, suffix = after.partition('hash = "')
    if not old_hash:
        raise SystemExit(f'hash not found: {name}')
    rest = suffix.split('"', 1)[1]
    text = before + found + prefix + 'hash = "' + digest + '"' + rest
Path(path).write_text(text)
PY

echo "synced TinyASR $version $rev ($source_hash) and model hashes"
