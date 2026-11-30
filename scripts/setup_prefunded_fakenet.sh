#!/usr/bin/env bash
# Prefunded fakenet bootstrap: mines, fans out, writes $BOOTSTRAP_STATE_DIR/snapshot/.
# See README.md in this directory for prerequisites, env vars, and how `nockville` loads the result.
set -euo pipefail

NOCKVILLE_ROOT="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
STATE_ROOT="${BOOTSTRAP_STATE_DIR:-"$NOCKVILLE_ROOT/.nockville"}"
[[ "$STATE_ROOT" = /* ]] || STATE_ROOT="$PWD/$STATE_ROOT"
RUNTIME_DIR="$STATE_ROOT/runtime"
NODE_DIR="$RUNTIME_DIR/node"
MINER_DIR="$RUNTIME_DIR/miner"
WALLETS_DIR="$STATE_ROOT/wallets"
SNAPSHOT_DIR="$STATE_ROOT/snapshot"
LOG_DIR="$STATE_ROOT/logs"
TX_WORK_DIR="$STATE_ROOT/tx-work"

NOCKCHAIN_BIN="${NOCKCHAIN_BIN:-nockchain}"
NOCKCHAIN_MINER_BIN="${NOCKCHAIN_MINER_BIN:-zk-pow-mine}"
NOCKCHAIN_WALLET_BIN="${NOCKCHAIN_WALLET_BIN:-nockchain-wallet}"

WALLET_COUNT="${NOCKVILLE_WALLET_COUNT:-10}"
NOCK_PER_WALLET="${NOCKVILLE_NOCK_PER_WALLET:-500}"
NICKS_PER_NOCK=65536
NICKS_PER_WALLET=$((NOCK_PER_WALLET * NICKS_PER_NOCK))

# Public block-explorer / JSON-style gRPC must not share a port with the wallet private server (both are separate Tonics listeners).
PUBLIC_GRPC_ADDR="${NOCKVILLE_PUBLIC_GRPC_ADDR:-127.0.0.1:5556}"
PRIVATE_GRPC_PORT="${NOCKVILLE_PRIVATE_GRPC_PORT:-5555}"
NODE_BIND="${NOCKVILLE_NODE_BIND:-/ip4/127.0.0.1/udp/3006/quic-v1}"
TARGET_HEIGHT="${NOCKVILLE_TARGET_HEIGHT:-10}"
CONFIRMATION_BLOCKS="${NOCKVILLE_CONFIRMATION_BLOCKS:-3}"
HEIGHT_POLL_SECONDS="${NOCKVILLE_HEIGHT_POLL_SECONDS:-5}"

node_pid=""
miner_pid=""

# Without a timeout, EXIT-trap `wait` on node/miner can block forever if SIGINT is ignored or slow.
wait_pid_or_kill() {
  local pid="$1"
  local label="${2:-process}"
  local max_wait="${NOCKVILLE_CLEANUP_WAIT_SECONDS:-20}"
  local steps=$((max_wait * 10))
  local i=0
  [[ -n "$pid" ]] || return 0
  kill -0 "$pid" 2>/dev/null || return 0
  while (( i < steps )); do
    kill -0 "$pid" 2>/dev/null || break
    sleep 0.1
    ((i++)) || true
  done
  if kill -0 "$pid" 2>/dev/null; then
    echo "[nockville] cleanup: $label (pid $pid) still up after ${max_wait}s; sending SIGKILL" >&2
    kill -KILL "$pid" 2>/dev/null || true
  fi
  wait "$pid" 2>/dev/null || true
}

cleanup() {
  if [[ -n "${miner_pid}" ]] && kill -0 "${miner_pid}" 2>/dev/null; then
    kill -INT "${miner_pid}" 2>/dev/null || true
  fi
  if [[ -n "${node_pid}" ]] && kill -0 "${node_pid}" 2>/dev/null; then
    kill -TERM "${node_pid}" 2>/dev/null || true
  fi
  wait_pid_or_kill "${miner_pid}" "miner"
  wait_pid_or_kill "${node_pid}" "node"
}
trap cleanup EXIT

require_bin() {
  if ! command -v "$1" >/dev/null 2>&1; then
    echo "Missing required binary: $1" >&2
    echo "Run $NOCKVILLE_ROOT/scripts/install_nockchain_release.sh and add ~/.nockville/bin to PATH." >&2
    echo "See $NOCKVILLE_ROOT/scripts/README.md (bootstrap) and $NOCKVILLE_ROOT/README.md (CLI)." >&2
    exit 1
  fi
}

# Newer wallets support --fakenet (matches local fakenet constants). Older installs reject the flag.
require_wallet_fakenet_support() {
  local help_raw
  if ! help_raw="$("$NOCKCHAIN_WALLET_BIN" --help 2>&1)"; then
    echo "Could not run: $NOCKCHAIN_WALLET_BIN --help" >&2
    exit 1
  fi
  if ! grep -qE '(^|[[:space:]])--fakenet([[:space:]]|=|$)' <<<"$help_raw"; then
    echo "Your wallet binary does not support --fakenet:" >&2
    echo "  $NOCKCHAIN_WALLET_BIN" >&2
    echo "Install a current build from the nockchain repo (e.g. \`make install-nockchain-wallet\`)," >&2
    echo "or set NOCKCHAIN_WALLET_BIN to the freshly built binary path." >&2
    exit 1
  fi
}

wallet_cmd() {
  local home="$1"
  shift
  NOCKAPP_HOME="$home" "$NOCKCHAIN_WALLET_BIN" --fakenet --color never "$@"
}

# Wallet markdown is rendered with termimad (### headings are not preserved literally on stdout).
strip_wallet_ansi() {
  perl -pe 's/\e\[[0-9;]*m//g; s/\0//g' 2>/dev/null || tr -d '\0'
}

# Normalize wallet CLI text before parsing numbers/lines (termimad may wrap numerals in * for bold;
# Nock addresses are base58 and never contain *).
wallet_plain_text() {
  strip_wallet_ansi | tr -d '*'
}

# Reads list-master-addresses output; prefers the row marked "(active)".
parse_wallet_address_from_list_masters() {
  local addr
  addr="$(printf '%s\n' "$1" | grep -F '(active)' | sed -nE 's/.*Address:[[:space:]]*([1-9A-HJ-NP-Za-km-z]+).*/\1/p' | head -n1)"
  if [[ -z "$addr" ]]; then
    addr="$(printf '%s\n' "$1" | grep -F -- '- Address:' | sed -nE 's/.*Address:[[:space:]]*([1-9A-HJ-NP-Za-km-z]+).*/\1/p' | head -n1)"
  fi
  printf '%s' "$addr"
}

# show-seedphrase wraps the mnemonic in quotes and may wrap across lines; ends before "- Version:".
parse_wallet_seedphrase_from_show() {
  printf '%s\n' "$1" | perl -0777 -ne '
    if (/Seed Phrase:\s*\x27([\s\S]*?)\x27\s*\n- Version:/) {
      $_ = $1;
      s/\s+/ /g;
      s/^\s+//;
      s/\s+$//;
      print;
      exit 0;
    }
    if (/Seed Phrase:\s*(.+?)\s*\n- Version:/s) {
      $_ = $1;
      s/\s+/ /g;
      s/^\x27//;
      s/\x27$//;
      s/^\s+//;
      s/\s+$//;
      print;
    }
  '
}

# Nockchain HD master extended private key from show-master-zprv (may wrap across lines before "(save for import)").
parse_wallet_master_zprv_from_show() {
  printf '%s\n' "$1" | perl -0777 -ne \
    'if (/Extended Private Key:\s*(.+?)\s*\(save for import\)/s) { $_=$1; s/\s+//g; print }'
}

current_height() {
  local home="$1"
  local output line
  # Prefer show-balance: O(1) output. list-notes grows with every coinbase/note and
  # blocks for a long time on a mined treasury wallet.
  output="$(wallet_cmd "$home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    show-balance || true)"
  output="$(printf '%s' "$output" | wallet_plain_text)"
  if [[ "$output" =~ at[[:space:]]+height[[:space:]]+([0-9]+) ]]; then
    printf '%s' "${BASH_REMATCH[1]}"
    return
  fi

  output="$(wallet_cmd "$home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    list-notes || true)"
  output="$(printf '%s' "$output" | wallet_plain_text)"
  while IFS= read -r line || [[ -n "$line" ]]; do
    if [[ "$line" =~ -\ Height:[[:space:]]*([0-9]+) ]]; then
      printf '%s' "${BASH_REMATCH[1]}"
      return
    fi
  done <<< "$output"
  printf ''
}

# Parses "Number of Notes" / "Balance: … nicks" from show-balance (after wallet_plain_text).
parse_show_balance_note_and_nick_totals() {
  local plain="$1"
  local notes nicks
  notes="$(printf '%s' "$plain" | perl -ne 'print int($1) if /\bNumber\s+of\s+Notes:\s*(?:[^\d]*)(\d+)/')"
  nicks="$(printf '%s' "$plain" | perl -ne 'print $1 if /\bBalance \(raw\):\s*(\d+)\s+nicks\b/')"
  printf '%s\t%s' "${notes:-0}" "${nicks:-0}"
}

# Same check you run by hand: only notes keyed to this v1 PKH (smaller output than full list-notes at high heights).
wallet_list_notes_by_address_file_has_note() {
  local home="$1"
  local addr_file="$2"
  local addr sample
  addr="$(tr -d '[:space:]' <"$addr_file" 2>/dev/null || true)"
  [[ -n "$addr" ]] || return 1
  sample="$(wallet_cmd "$home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    list-notes-by-address "$addr" 2>&1 | wallet_plain_text)"
  printf '%s' "$sample" | grep -Fq 'Note Information'
}

require_treasury_mined_balance_or_exit() {
  local home="$1"
  [[ "${NOCKVILLE_SKIP_TREASURY_MINED_CHECK:-0}" == "1" ]] && return 0
  echo "Verifying treasury wallet sees mined balances (same tree the miner pays)..."
  local raw plain notes nicks
  raw="$(wallet_cmd "$home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    show-balance 2>&1 || true)"
  plain="$(printf '%s' "$raw" | wallet_plain_text)"
  if ! [[ "$plain" =~ at[[:space:]]+height[[:space:]]+[0-9]+ ]]; then
    echo "[nockville] treasury show-balance did not produce an 'at height N' line; check node private gRPC on port $PRIVATE_GRPC_PORT (wallet --client private)." >&2
    printf '%s\n' "$raw" >&2
    exit 1
  fi
  if ! printf '%s' "$plain" | grep -q 'Number of Notes'; then
    echo "[nockville] show-balance missing expected 'Number of Notes' summary line." >&2
    printf '%s\n' "$raw" >&2
    exit 1
  fi
  IFS=$'\t' read -r notes nicks <<<"$(parse_show_balance_note_and_nick_totals "$plain")"
  notes="${notes:-0}"
  nicks="${nicks:-0}"
  if (( notes >= 1 || nicks >= 1 )); then
    echo "Treasury funded on-chain shows $notes note(s), $nicks nick(s)."
    return 0
  fi
  if wallet_list_notes_by_address_file_has_note "$home" "$WALLETS_DIR/treasury.address"; then
    echo "[nockville] show-balance reports 0 nick(s) but list-notes-by-address (treasury.address) shows notes; treating treasury as funded." >&2
    echo "Treasury funded (confirmed via list-notes-by-address)."
    return 0
  fi
  local file_addr active_addr lm
  file_addr="$(tr -d '[:space:]' <"$WALLETS_DIR/treasury.address" 2>/dev/null || true)"
  lm="$(wallet_cmd "$home" list-master-addresses 2>/dev/null | wallet_plain_text || true)"
  active_addr="$(parse_wallet_address_from_list_masters "$lm")"
  echo "[nockville] treasury show-balance empty and list-notes-by-address shows no treasury notes after target height." >&2
  if [[ -n "$file_addr" && -n "$active_addr" && "$file_addr" == "$active_addr" ]]; then
    echo "[nockville] treasury.address matches list-master-addresses (active) — miner PKH aligns; problem is balance not landing in the wallet state." >&2
    echo "[nockville] Check: same nockchain commit for nockchain + nockchain-wallet; NOCKAPP_HOME=$home" >&2
    echo "[nockville] Local public gRPC often does not implement wallet GetBalance (UNIMPLEMENTED) — rely on --client private." >&2
  else
    echo "[nockville] treasury.address ($(printf '%s' "${file_addr:-missing}") ...) vs active ($(printf '%s' "${active_addr:-missing}") ...) — miner PKH may not match this wallet." >&2
  fi
  echo "--- treasury.address (miner --mining-pkh) ---" >&2
  cat "$WALLETS_DIR/treasury.address" >&2 || true
  echo "--- list-master-addresses (active PKH expected to match treasury.address) ---" >&2
  wallet_cmd "$home" list-master-addresses 2>&1 | strip_wallet_ansi | sed -n '1,40p' >&2 || true
  echo "--- tail node.log (consensus accepts blocks here) --- " >&2
  tail -n 40 "$LOG_DIR/node.log" >&2 || true
  echo "--- tail miner.log (pow / peer to node) ---" >&2
  tail -n 40 "$LOG_DIR/miner.log" >&2 || true
  exit 1
}

require_fanout_receiver_sample_or_exit() {
  local receiver_home="$1"
  [[ "${NOCKVILLE_SKIP_FANOUT_CHECK:-0}" == "1" ]] && return 0
  local raw plain notes nicks
  raw="$(wallet_cmd "$receiver_home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    show-balance 2>&1 || true)"
  plain="$(printf '%s' "$raw" | wallet_plain_text)"
  if ! printf '%s' "$plain" | grep -q 'Number of Notes'; then
    echo "[nockville] funded wallet $(basename "$receiver_home"): show-balance missing 'Number of Notes'." >&2
    printf '%s\n' "$raw" >&2
    exit 1
  fi
  IFS=$'\t' read -r notes nicks <<<"$(parse_show_balance_note_and_nick_totals "$plain")"
  notes="${notes:-0}"
  nicks="${nicks:-0}"
  if (( notes >= 1 && nicks >= 1 )); then
    echo "$(basename "$receiver_home") confirms receipt: $notes note(s), $nicks nick(s)."
    return 0
  fi
  local recv_addr_file
  recv_addr_file="$(dirname "$receiver_home")/$(basename "$receiver_home").address"
  if wallet_list_notes_by_address_file_has_note "$receiver_home" "$recv_addr_file"; then
    echo "[nockville] receiver $(basename "$receiver_home"): show-balance 0 but list-notes-by-address shows notes (wallet summary skim quirk)." >&2
    echo "$(basename "$receiver_home") confirms receipt (list-notes-by-address)."
    return 0
  fi
  echo "[nockville] funded wallet ($(basename "$receiver_home")) shows no receipt after send-tx (show-balance and list-notes-by-address)." >&2
  printf '%s\n' "$raw" >&2
  tail -n 80 "$LOG_DIR/node.log" >&2 || true
  exit 1
}

assert_treasury_file_matches_active_master() {
  local home="$1"
  local addr_file="$2"
  local list_out file_addr active_addr
  file_addr="$(tr -d '[:space:]' <"$addr_file")"
  list_out="$(wallet_cmd "$home" list-master-addresses 2>/dev/null | wallet_plain_text || true)"
  active_addr="$(parse_wallet_address_from_list_masters "$list_out")"
  if [[ -z "$active_addr" || "$active_addr" != "$file_addr" ]]; then
    echo "[nockville] treasury.address on disk does not match list-master-addresses (active): file=$file_addr active=$active_addr" >&2
    exit 1
  fi
}

wait_for_grpc() {
  echo "Waiting for wallet private gRPC (127.0.0.1:$PRIVATE_GRPC_PORT)…"
  for _ in {1..900}; do
    kill -0 "$node_pid" 2>/dev/null || { echo "Node exited. See $LOG_DIR/node.log" >&2; exit 1; }
    if (echo >"/dev/tcp/127.0.0.1/$PRIVATE_GRPC_PORT") >/dev/null 2>&1; then
      echo "gRPC is reachable."
      return 0
    fi
    sleep 1
  done
  echo "Timed out waiting for gRPC on port $PRIVATE_GRPC_PORT" >&2
  exit 1
}

wait_until_height() {
  local home="$1"
  local target="$2"
  local height="0"
  while true; do
    if ! kill -0 "$node_pid" 2>/dev/null || ! kill -0 "$miner_pid" 2>/dev/null; then
      echo "Node or miner exited. See $LOG_DIR." >&2
      exit 1
    fi
    printf >&2 '[nockville] querying chain height '
    height="$(current_height "$home")"
    height="${height:-0}"
    printf >&2 '(done)\n'
    echo "Current fakenet height: $height / $target"
    if (( height >= target )); then
      break
    fi
    sleep "$HEIGHT_POLL_SECONDS"
  done
}

generate_wallet() {
  local name="$1"
  local home="$2"
  local prefix="$3"

  rm -rf "$home"
  mkdir -p "$home"

  local address_file="${prefix}.address"
  local seed_file="${prefix}.seedphrase"
  local zprv_file="${prefix}.master-zprv.txt"

  # Keygen output is rendered for the terminal; scrape follow-up commands instead.
  wallet_cmd "$home" --new keygen >/dev/null

  local list_out seed_out zprv_out
  list_out="$(wallet_cmd "$home" list-master-addresses | strip_wallet_ansi)"
  seed_out="$(wallet_cmd "$home" show-seedphrase | strip_wallet_ansi)"
  zprv_out="$(wallet_cmd "$home" show-master-zprv | strip_wallet_ansi)"

  local address
  address="$(parse_wallet_address_from_list_masters "$list_out")"
  local seed_phrase
  seed_phrase="$(parse_wallet_seedphrase_from_show "$seed_out")"
  local master_zprv
  master_zprv="$(parse_wallet_master_zprv_from_show "$zprv_out")"

  if [[ -z "$address" || -z "$seed_phrase" ]]; then
    echo "Could not parse wallet output for $name (expected list-master-addresses + show-seedphrase lines)." >&2
    exit 1
  fi
  if [[ -z "$master_zprv" ]]; then
    echo "Could not parse Nockchain master extended private key (show-master-zprv) for $name." >&2
    exit 1
  fi

  printf '%s\n' "$address" >"$address_file"
  printf '%s\n' "$seed_phrase" >"$seed_file"
  printf '%s\n' "$master_zprv" >"$zprv_file"
}

start_node() {
  mkdir -p "$NODE_DIR" "$LOG_DIR"
  (
    cd "$NODE_DIR"
    exec "$NOCKCHAIN_BIN" \
      --new \
      --fakenet \
      --allow-unauthenticated-private-grpc \
      --no-default-peers \
      --bind-public-grpc-addr "$PUBLIC_GRPC_ADDR" \
      --bind-private-grpc-port "$PRIVATE_GRPC_PORT" \
      --bind "$NODE_BIND" \
      > "$LOG_DIR/node.log" 2>&1
  ) &
  node_pid="$!"
}

start_miner() {
  local mining_pkh="$1"
  mkdir -p "$MINER_DIR" "$LOG_DIR"
  (
    cd "$MINER_DIR"
    exec "$NOCKCHAIN_MINER_BIN" \
      --node-addr "http://127.0.0.1:$PRIVATE_GRPC_PORT" \
      --mining-pkh "$mining_pkh" \
      --num-threads 1 \
      > "$LOG_DIR/miner.log" 2>&1
  ) &
  miner_pid="$!"
}

main() {
  require_bin "$NOCKCHAIN_BIN"
  require_bin "$NOCKCHAIN_MINER_BIN"
  require_bin "$NOCKCHAIN_WALLET_BIN"
  require_wallet_fakenet_support

  echo "Creating fresh bootstrap state dir at $STATE_ROOT"
  rm -rf "$STATE_ROOT"
  mkdir -p "$WALLETS_DIR" "$LOG_DIR" "$TX_WORK_DIR"

  local treasury_home="$WALLETS_DIR/treasury"
  echo "Generating treasury wallet..."
  generate_wallet "treasury" "$treasury_home" "$WALLETS_DIR/treasury"
  assert_treasury_file_matches_active_master "$treasury_home" "$WALLETS_DIR/treasury.address"
  local treasury_address
  treasury_address="$(<"$WALLETS_DIR/treasury.address")"
  local treasury_seed
  treasury_seed="$(<"$WALLETS_DIR/treasury.seedphrase")"

  local seedphrases_tsv="$WALLETS_DIR/seedphrases.tsv"
  printf 'id\taddress\tseedphrase\n' >"$seedphrases_tsv"
  printf 'treasury\t%s\t%s\n' "$treasury_address" "$treasury_seed" >>"$seedphrases_tsv"

  echo "Generating $WALLET_COUNT funded wallets..."
  for i in $(seq 1 "$WALLET_COUNT"); do
    local wallet_home="$WALLETS_DIR/wallet-$i"
    generate_wallet "wallet-$i" "$wallet_home" "$WALLETS_DIR/wallet-$i"
    printf 'wallet-%s\t%s\t%s\n' \
      "$i" \
      "$(<"$WALLETS_DIR/wallet-$i.address")" \
      "$(<"$WALLETS_DIR/wallet-$i.seedphrase")" \
      >>"$seedphrases_tsv"
  done

  echo "Starting fakenet node and miner. Logs: $LOG_DIR"
  start_node
  wait_for_grpc
  start_miner "$treasury_address"

  echo "Mining treasury funds to height $TARGET_HEIGHT..."
  wait_until_height "$treasury_home" "$TARGET_HEIGHT"
  require_treasury_mined_balance_or_exit "$treasury_home"

  echo "Creating one transaction with $WALLET_COUNT outputs of $NOCK_PER_WALLET NOCK..."
  rm -rf "$TX_WORK_DIR/txs"
  mkdir -p "$TX_WORK_DIR"
  pushd "$TX_WORK_DIR" >/dev/null

  local recipient_args=()
  for i in $(seq 1 "$WALLET_COUNT"); do
    local address
    address="$(<"$WALLETS_DIR/wallet-$i.address")"
    recipient_args+=(--to "$address" --amount "$NOCK_PER_WALLET")
  done

  wallet_cmd "$treasury_home" \
    --client private \
    --private-grpc-server-port "$PRIVATE_GRPC_PORT" \
    create-tx \
    "${recipient_args[@]}"

  local tx_path
  tx_path="$(ls -t txs/*.tx | sed -n '1p')"
  if [[ -z "$tx_path" ]]; then
    echo "create-tx did not produce a tx file under $TX_WORK_DIR/txs" >&2
    exit 1
  fi

  # The wallet waits for the public submission driver's acknowledgement on exit.
  local submit_addr="$PUBLIC_GRPC_ADDR"
  case "$submit_addr" in
    0.0.0.0:*) submit_addr="127.0.0.1:${submit_addr##*:}" ;;
    "[::]:"*) submit_addr="[::1]:${submit_addr##*:}" ;;
  esac
  wallet_cmd "$treasury_home" \
    --client public --public-grpc-server-addr "$submit_addr" \
    send-tx "$tx_path"
  popd >/dev/null

  local post_tx_height
  post_tx_height="$(current_height "$treasury_home")"
  post_tx_height="${post_tx_height:-$TARGET_HEIGHT}"
  wait_until_height "$treasury_home" "$((post_tx_height + CONFIRMATION_BLOCKS))"
  require_fanout_receiver_sample_or_exit "$WALLETS_DIR/wallet-1"

  local secrets_manifest="$WALLETS_DIR/SECRETS.md"
  {
    printf '%s\n' "# Nockville dev wallet secrets (fakenet only)"
    printf '%s\n' ''
    printf '%s\n' "Treat this directory like **production-grade key material**. Do **not** commit it (bootstrap state under \`.nockville/\` is gitignored)."
    printf '%s\n' ''
    printf '%s\n' "## Secrets on disk"
    printf '%s\n' ''
    printf '%s\n' '- **`seedphrases.tsv`** — one row per wallet: `id`, base58 **address**, **seedphrase** (tab-separated). Includes **treasury** and every **wallet-N** (**Nockchain** funds / `nockchain-wallet`).'
    printf '%s\n' '- **`treasury.seedphrase`** / **`wallet-N.seedphrase`** — mnemonic, one line each (with **`*.address`**).'
    printf '%s\n' '- **`treasury.master-zprv.txt`** / **`wallet-N.master-zprv.txt`** — Nockchain **master extended private key** from `show-master-zprv` (import with \`import-keys --key\`; same capability as the seed phrase).'
    printf '%s\n' ''
    printf '%s\n' "## Index"
    printf '%s\n' ''
    printf '%s\n' "| id | Nock address | seedphrase file | master zprv file |"
    printf '%s\n' "| --- | --- | --- | --- |"
    printf '%s\n' "| treasury | treasury.address | treasury.seedphrase | treasury.master-zprv.txt |"
    for i in $(seq 1 "$WALLET_COUNT"); do
      printf '%s\n' "| wallet-$i | wallet-$i.address | wallet-$i.seedphrase | wallet-$i.master-zprv.txt |"
    done
  } >"$secrets_manifest"

  echo "Stopping node and miner before exporting portable states..."
  kill -TERM "$miner_pid" 2>/dev/null || true
  wait_pid_or_kill "$miner_pid" "miner"
  miner_pid=""
  local final_height
  final_height="$(current_height "$treasury_home")"
  if [[ -z "$final_height" ]] || (( final_height < post_tx_height + CONFIRMATION_BLOCKS )); then
    echo "Could not verify the final chain height before export." >&2
    exit 1
  fi
  cleanup
  trap - EXIT

  local snapshot_stage="$STATE_ROOT/snapshot.new"
  mkdir -p "$snapshot_stage/wallets"
  (
    cd "$NODE_DIR"
    "$NOCKCHAIN_BIN" --fakenet --allow-unauthenticated-private-grpc \
      --export-state-jam "$snapshot_stage/state.jam" > "$LOG_DIR/export.log" 2>&1
  )
  for wallet_file in "$WALLETS_DIR"/*; do
    if [[ -d "$wallet_file" ]]; then
      local dest="$snapshot_stage/wallets/$(basename "$wallet_file")"
      mkdir -p "$dest"
      wallet_cmd "$wallet_file" --export-state-jam "$dest/state.jam" list-master-addresses >/dev/null
    else
      cp "$wallet_file" "$snapshot_stage/wallets/"
    fi
  done

  cat > "$snapshot_stage/manifest.toml" <<EOF
version = 2
height_at_snapshot = $final_height
mining_target_height = $TARGET_HEIGHT
fund_nock_per_wallet = $NOCK_PER_WALLET
fund_wallet_count = $WALLET_COUNT
nicks_per_nock = $NICKS_PER_NOCK
confirmation_blocks_after_send = $CONFIRMATION_BLOCKS

[[ledger]]
phase = "mining"
detail = "Fakenet coinbase paid to treasury (mining PKH) while advancing the chain to height $TARGET_HEIGHT."

[[ledger]]
phase = "fan-out"
detail = "Treasury broadcasts one multi-output tx funding wallet-1..wallet-$WALLET_COUNT with $NOCK_PER_WALLET NOCK ($NICKS_PER_WALLET nicks) each after send-tx, then mined through $CONFIRMATION_BLOCKS confirmations (snapshot finalized at height $final_height)."
EOF

  cat > "$snapshot_stage/README.md" <<EOF
# Nockville Prefunded Fakenet Snapshot

- Wallet count: $WALLET_COUNT
- NOCK per wallet: $NOCK_PER_WALLET
- Nicks per wallet: $NICKS_PER_WALLET
- Treasury address: $treasury_address
- Public/private gRPC: $PUBLIC_GRPC_ADDR
- Node bind: $NODE_BIND
- Frozen manifest: **\`manifest.toml\`** — chain height after confirmations, payout amounts (metadata for tooling / humans)

Nock wallet material (**addresses**, **seed phrases**, **\`*.master-zprv.txt\`**) lives under **\`wallets/\`**; \`seedphrases.tsv\` lists id / address / seedphrase.

See \`wallets/SECRETS.md\` for an index.

Run the fakenet from \`<nockville>\` with the \`nockville\` CLI; snapshot consumption is documented in \`scripts/README.md\` and \`README.md\`.

EOF

  mv "$snapshot_stage" "$SNAPSHOT_DIR"
  echo "Snapshot ready at $SNAPSHOT_DIR"
  echo "Seed phrases: $SNAPSHOT_DIR/wallets/seedphrases.tsv"
  echo "Master zprv (Nockchain): $SNAPSHOT_DIR/wallets/*.master-zprv.txt"
  echo "Wallet secrets manifest: $SNAPSHOT_DIR/wallets/SECRETS.md"
  echo "Next: build and run nockville from $NOCKVILLE_ROOT — see README.md and scripts/README.md."
}

main "$@"
