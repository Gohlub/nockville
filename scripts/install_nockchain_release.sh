#!/usr/bin/env bash
# Build the Nockville runtime from one upstream revision.
set -euo pipefail

REVISION=ed1edfcc988d1a6846e4dfdb10eff0fd05295ff4
REPO=${NOCKCHAIN_GITHUB_REPO:-nockchain/nockchain}
PREFIX=${NOCKCHAIN_INSTALL_PREFIX:-"${HOME:?}/.nockville/bin"}

binaries=(nockchain zk-pow-mine nockchain-wallet)
while (( $# )); do
  case "$1" in
    --wallet)
      # Compatibility with the original installer.
      ;;
    -h|--help)
      cat <<HELP
Usage: install_nockchain_release.sh [--wallet]

Build nockchain, zk-pow-mine and nockchain-wallet from the same commit.
Requires Git, rustup, Make, Clang/LLVM, CMake and protoc.

NOCKCHAIN_REVISION        upstream Git commit (default: $REVISION)
NOCKCHAIN_INSTALL_PREFIX  installation directory (default: ~/.nockville/bin)
NOCKCHAIN_GITHUB_REPO     upstream repository (default: nockchain/nockchain)
HELP
      exit 0 ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
  shift
done

# Accept the previous release-tag override as a Git ref.
ref=${NOCKCHAIN_REVISION:-${NOCKCHAIN_RELEASE_TAG:-$REVISION}}
[[ "$ref" != latest ]] || ref=HEAD
build_dir=$(mktemp -d)
trap 'rm -rf "$build_dir"' EXIT
mkdir -p "$PREFIX"
PREFIX=$(cd "$PREFIX" && pwd)
cd "$build_dir"
git init -q
git fetch --depth=1 -- "https://github.com/$REPO.git" "$ref"
git checkout -q --detach FETCH_HEAD
echo "Building $REPO at $(git rev-parse HEAD)"
export CARGO_TARGET_DIR="$build_dir/target"
cargo build --release --locked -p honk --bin honk

# Use upstream's native compiler and share compiled imports across the kernels.
build_kernel() {
  local asset="$1" entry="$2"
  target/release/honk --new --cache-dir "$build_dir/kernel-cache" \
    --output "assets/$asset" --prelude hoon/common/hoon.hoon "hoon/apps/$entry" hoon
}
build_kernel miner.jam dumbnet/miner.hoon
build_kernel wal.jam wallet/wallet.hoon
build_kernel dumb.jam dumbnet/outer.hoon

cargo build --release --locked --bin nockchain --bin zk-pow-mine --bin nockchain-wallet
for binary in "${binaries[@]}"; do
  install -m 0755 "target/release/$binary" "$PREFIX/$binary"
done
echo "Installed ${binaries[*]} in $PREFIX"
echo "  export PATH=\"$PREFIX:\$PATH\""
