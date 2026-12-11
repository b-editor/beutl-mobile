#!/usr/bin/env bash
# Fetches Beutl's remote control protocol schema at a pinned commit and regenerates
# the Swift protocol types from it.
#
#   scripts/update-protocol.sh            # regenerate from the commit in protocol/BEUTL_COMMIT
#   scripts/update-protocol.sh <commit>   # pin another b-editor/beutl commit (SHA, branch or tag), then regenerate
#
# CI runs it without arguments and fails when the result differs from what is committed.
set -euo pipefail

root="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
commit_file="$root/protocol/BEUTL_COMMIT"
schema_file="$root/protocol/protocol.schema.json"
swift_file="$root/ios/BeutlMobile/Protocol/RemoteProtocol.generated.swift"

if [[ $# -gt 1 ]]; then
  echo "usage: $0 [beutl-commit]" >&2
  exit 2
fi

if [[ $# -eq 1 ]]; then
  # Resolve branches and tags to a full SHA so the pin never moves.
  commit="$(curl -fsSL -H 'Accept: application/vnd.github.sha' \
    "https://api.github.com/repos/b-editor/beutl/commits/$1")"
  echo "$commit" > "$commit_file"
fi

commit="$(tr -d '[:space:]' < "$commit_file")"
if [[ ! "$commit" =~ ^[0-9a-f]{40}$ ]]; then
  echo "error: $commit_file must hold a full 40-character commit SHA, got '$commit'" >&2
  exit 1
fi

tmp="$(mktemp)"
trap 'rm -f "$tmp"' EXIT
curl -fsSL "https://raw.githubusercontent.com/b-editor/beutl/$commit/docs/remote-control/protocol.schema.json" -o "$tmp"
mv "$tmp" "$schema_file"
trap - EXIT

mkdir -p "$(dirname "$swift_file")"
python3 "$root/scripts/generate-swift-protocol.py" "$schema_file" "$swift_file" "$commit"
echo "Generated ${swift_file#"$root"/} from b-editor/beutl@$commit"
