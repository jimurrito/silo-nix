#!/usr/bin/env bash
# Bump Silo to the newest release (or the tag given as $1) and refresh every
# hash that depends on it: source, pnpm deps and Go modules.
#
#   ./update.sh            # latest GitHub release
#   ./update.sh v0.25.0    # a specific tag
#
# silo-ffmpeg is pinned separately in pkgs/silo-ffmpeg.nix; bump it by hand
# when upstream's Dockerfile moves SILO_FFMPEG_VERSION (this script warns).
set -euo pipefail

cd "$(dirname "${BASH_SOURCE[0]}")"
repo=Silo-Server/silo-server
src=pkgs/silo-source.nix
system=$(nix eval --raw --impure --expr builtins.currentSystem)
fake=sha256-AAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAAA=

tag=${1:-$(curl -fsSL "https://api.github.com/repos/$repo/releases/latest" | jq -r .tag_name)}
version=${tag#v}
current=$(sed -n 's/^  version = "\(.*\)";/\1/p' "$src")
if [[ "$version" == "$current" && -z "${FORCE:-}" ]]; then
  echo "Already at $version (FORCE=1 to refresh hashes anyway)."
  exit 0
fi
echo "Updating silo $current -> $version"

rev=$(curl -fsSL "https://api.github.com/repos/$repo/commits/$tag" | jq -r .sha)
date=$(curl -fsSL "https://api.github.com/repos/$repo/commits/$rev" |
  jq -r '.commit.committer.date | fromdateiso8601 | strftime("%Y-%m-%dT%H:%M:%SZ")')
hash=$(nix flake prefetch --json "github:$repo/$rev" | jq -r .hash)

sed -i \
  -e "s|^  version = \".*\";|  version = \"$version\";|" \
  -e "s|^  rev = \".*\";|  rev = \"$rev\";|" \
  -e "s|^  hash = \".*\";|  hash = \"$hash\";|" \
  -e "s|^    date = \".*\";|    date = \"$date\";|" \
  "$src"

# Build $1 with $3's hash faked, and write the hash Nix reports into $3.
refresh_hash() {
  local attr=$1 pattern=$2 file=$3
  sed -i "s|$pattern = \"sha256-[^\"]*\";|$pattern = \"$fake\";|" "$file"
  local got
  got=$(nix build --no-link ".#packages.$system.$attr" 2>&1 | sed -n 's/.*got: *\(sha256-[^ ]*\).*/\1/p' | head -1 || true)
  if [[ -z "$got" ]]; then
    echo "error: could not determine the new hash for $attr" >&2
    exit 1
  fi
  sed -i "s|$pattern = \"$fake\";|$pattern = \"$got\";|" "$file"
  echo "  $attr: $got"
}

# New files must be known to git for the flake to see them.
git add -N pkgs/ 2>/dev/null || true
refresh_hash silo-web.pnpmDeps "    hash" pkgs/silo-web.nix
refresh_hash silo-server.goModules "  vendorHash" pkgs/silo-server.nix

# Warn when upstream moved to another silo-ffmpeg.
want=$(curl -fsSL "https://raw.githubusercontent.com/$repo/$rev/Dockerfile" |
  sed -n 's/^ARG SILO_FFMPEG_VERSION=//p')
have=$(sed -n 's/^  siloFfmpegVersion = "\(.*\)";/\1/p' pkgs/silo-ffmpeg.nix)
if [[ "$want" != "$have" ]]; then
  echo "warning: upstream now ships silo-ffmpeg $want, this flake builds $have; bump pkgs/silo-ffmpeg.nix" >&2
fi

echo "Done. Build and test with: nix flake check -L"
