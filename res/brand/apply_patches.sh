#!/usr/bin/env bash
# Apply tracked olbel Desk patches to git submodules idempotently.
# Keeps submodules clean in git while guaranteeing fresh-checkout build reproducibility.
set -euo pipefail

repo_root="$(cd "$(dirname "$0")/../.." && pwd)"
patch_file="$repo_root/res/brand/patches/hbb_common_ws_nodelay.patch"
submodule="$repo_root/libs/hbb_common"

if [ ! -d "$submodule" ]; then
  echo "error: submodule missing at $submodule" >&2
  exit 1
fi

if git -C "$submodule" apply --reverse --check "$patch_file" 2>/dev/null; then
  echo "hbb_common_ws_nodelay.patch already applied."
  exit 0
fi

git -C "$submodule" apply --check "$patch_file"
git -C "$submodule" apply "$patch_file"
echo "Applied hbb_common_ws_nodelay.patch successfully."
