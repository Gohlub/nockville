#!/usr/bin/env bash
# Install nockchain from GitHub releases (optional: nockchain-wallet with --wallet).
# Usage:
#   ./scripts/install_nockchain_release.sh              # node + miner only (nockville)
#   ./scripts/install_nockchain_release.sh --wallet       # + nockchain-wallet (bootstrap)
#   ./scripts/install_nockchain_release.sh --help
#   NOCKCHAIN_INSTALL_PREFIX=~/.local/bin ./scripts/install_nockchain_release.sh --wallet
set -euo pipefail

REPO_OWNER_REPO="${NOCKCHAIN_GITHUB_REPO:-nockchain/nockchain}"
BASE_URL="https://github.com/${REPO_OWNER_REPO}/releases"
TAG="${NOCKCHAIN_RELEASE_TAG:-latest}"
PREFIX="${NOCKCHAIN_INSTALL_PREFIX:-"${HOME:?}/.nockville/bin"}"

WITH_WALLET=0
while [[ $# -gt 0 ]]; do
  case "$1" in
    --wallet)
      WITH_WALLET=1
      shift
      ;;
    -h | --help)
      cat <<'EOF'
Usage: install_nockchain_release.sh [OPTIONS]

  (default)   Install nockchain only (enough for the nockville CLI).
  --wallet    Also install nockchain-wallet (for scripts/setup_prefunded_fakenet.sh).

Env:
  NOCKCHAIN_RELEASE_TAG       "latest" or a release tag (e.g. build-…)
  NOCKCHAIN_INSTALL_PREFIX    default: ~/.nockville/bin
  NOCKCHAIN_GITHUB_REPO       default: nockchain/nockchain
EOF
      exit 0
      ;;
    *)
      echo "Unknown option: $1 (try --help)" >&2
      exit 1
      ;;
  esac
done

detect_triple() {
  local os arch
  os="$(uname -s)"
  arch="$(uname -m)"
  case "${os}_${arch}" in
    Darwin_arm64) echo aarch64-apple-darwin ;;
    Darwin_x86_64) echo x86_64-apple-darwin ;;
    Linux_x86_64) echo x86_64-unknown-linux-gnu ;;
    Linux_aarch64) echo aarch64-unknown-linux-gnu ;;
    *)
      echo "Unsupported platform: ${os} ${arch}" >&2
      echo "See ${BASE_URL} for available nockchain-*.tar.gz assets." >&2
      exit 1
      ;;
  esac
}

TRIPLE="$(detect_triple)"
mkdir -p "$PREFIX"
TMP="$(mktemp -d)"
trap 'rm -rf "$TMP"' EXIT

fetch_unpack() {
  local name="$1"
  local dest="$2"
  local url
  if [[ "$TAG" == "latest" ]]; then
    url="${BASE_URL}/latest/download/${name}-${TRIPLE}.tar.gz"
  else
    url="${BASE_URL}/download/${TAG}/${name}-${TRIPLE}.tar.gz"
  fi
  mkdir -p "$dest"
  local out="${TMP}/${name}.tar.gz"
  echo "[nockville] downloading ${url}" >&2
  curl -fsSL -o "$out" "$url"
  tar -xzf "$out" -C "$dest"
}

install_binary_from_tree() {
  local want="$1"
  local fromdir="$2"
  local path
  path="$(find "$fromdir" -type f -name "$want" ! -path '*/.*' 2>/dev/null | head -1)"
  if [[ -z "$path" || ! -f "$path" ]]; then
    echo "[nockville] could not find ${want} under extracted tree (see $fromdir)" >&2
    find "$fromdir" -type f 2>/dev/null | head -30 >&2
    exit 1
  fi
  install -m 0755 "$path" "${PREFIX}/${want}"
  echo "[nockville] installed ${PREFIX}/${want}" >&2
}

NC_EXTRACT="$TMP/nockchain"
W_EXTRACT="$TMP/nockchain-wallet"

fetch_unpack "nockchain" "$NC_EXTRACT"
install_binary_from_tree "nockchain" "$NC_EXTRACT"

if (( WITH_WALLET )); then
  fetch_unpack "nockchain-wallet" "$W_EXTRACT"
  install_binary_from_tree "nockchain-wallet" "$W_EXTRACT"
fi

echo "[nockville] done — prefix: $PREFIX"
echo "  export PATH=\"${PREFIX}:\$PATH\""
echo "  export NOCKCHAIN_BIN=\"${PREFIX}/nockchain\""
if (( WITH_WALLET )); then
  echo "  export NOCKCHAIN_WALLET_BIN=\"${PREFIX}/nockchain-wallet\""
fi
echo ""
echo "  ${PREFIX}/nockchain --version"
