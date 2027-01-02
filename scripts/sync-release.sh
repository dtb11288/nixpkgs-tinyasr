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
sparse_source=$(mktemp -d)
cleanup() {
  rm -rf "$sparse_source"
}
trap cleanup EXIT

# Mirror fetchFromGitHub's Git sparse checkout so the generated hash matches Nix.
git -C "$sparse_source" init --initial-branch=master >/dev/null
git -C "$sparse_source" remote add origin "https://github.com/$repo.git"
git -C "$sparse_source" config remote.origin.partialclonefilter blob:none
printf '%s\n' Cargo.toml include src LICENSE |
  git -C "$sparse_source" sparse-checkout set --stdin
git -C "$sparse_source" fetch --depth=1 origin "$rev"
git -C "$sparse_source" checkout --detach "$rev" >/dev/null
rm -rf "$sparse_source/.git"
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
