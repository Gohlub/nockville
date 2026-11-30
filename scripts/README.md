# Bootstrap (prefunded fakenet snapshot)

This folder is **separate from the Rust CLI**. It only generates a **frozen snapshot** — checkpoints + funded wallets — using **`nockchain`**, **`zk-pow-mine`** and **`nockchain-wallet`**. The **`nockville`** binary does not run this script; it **consumes** whatever snapshot you point it at (see below).

## Prerequisites

The bootstrap uses the same upstream `nockchain`, `zk-pow-mine` and `nockchain-wallet` binaries as the launcher. Install the build prerequisites listed in the [project README](../README.md), then run the installer from the repo root.

```bash
./scripts/install_nockchain_release.sh
export PATH="$HOME/.nockville/bin:$PATH"
```

The installer checks out one upstream commit, compiles its kernels and builds all three binaries with its Cargo lockfile. Use `NOCKCHAIN_INSTALL_PREFIX` to choose the destination and `NOCKCHAIN_REVISION` to test another compatible commit. The former `--wallet` option is accepted for existing scripts.

## Run the bootstrap

From the **`nockville/`** repo root:

```bash
./scripts/setup_prefunded_fakenet.sh
```

The script resets and repopulates **`BOOTSTRAP_STATE_DIR`** (default: **`<repo>/.nockville/`**):

| Path | Meaning |
|------|--------|
| **`runtime/`** | Temporary node + miner data while the script runs |
| **`wallets/`** | Live wallet trees during setup |
| **`snapshot/state.jam`** | Portable node state to ship or copy |
| **`snapshot/wallets/`** | Portable wallet states + `treasury.address`, `seedphrases.tsv`, etc. |
| **`snapshot/manifest.toml`** | Snapshot metadata (height, fan-out params, ledger blurbs) |

Wallet counts, mining height, and payouts are controlled with environment variables (defaults are small for a quick run):

| Variable | Default | Role |
|----------|---------|------|
| **`NOCKVILLE_WALLET_COUNT`** | `10` | Number of funded `wallet-N` homes |
| **`NOCKVILLE_NOCK_PER_WALLET`** | `500` | NOCK paid to each funded wallet (script uses nicks internally) |
| **`NOCKVILLE_TARGET_HEIGHT`** | `10` | Chain height before fan-out tx |
| **`NOCKVILLE_CONFIRMATION_BLOCKS`** | `3` | Extra blocks after sending the fan-out tx |
| **`NOCKVILLE_HEIGHT_POLL_SECONDS`** | `5` | Polling interval while waiting on height |
| **`NOCKVILLE_CLEANUP_WAIT_SECONDS`** | `20` | Grace period before SIGKILL on node/miner during cleanup |
| **`NOCKVILLE_SKIP_TREASURY_MINED_CHECK`** | unset | Set to `1` only to bypass treasury balance gate |
| **`NOCKVILLE_SKIP_FANOUT_CHECK`** | unset | Set to `1` only to bypass wallet-1 receipt gate |

Ports and libp2p bind (must match what you use when you run **`nockville`**):

| Variable | Default |
|----------|---------|
| **`NOCKVILLE_PUBLIC_GRPC_ADDR`** | `127.0.0.1:5556` |
| **`NOCKVILLE_PRIVATE_GRPC_PORT`** | `5555` |
| **`NOCKVILLE_NODE_BIND`** | `/ip4/127.0.0.1/udp/3006/quic-v1` |

The miner connects to the private gRPC port. The node binds this port on loopback.

Override the bootstrap state directory:

| Variable | Meaning |
|----------|--------|
| **`BOOTSTRAP_STATE_DIR`** | Defaults to **`<repo>/.nockville/`** if unset |

Binaries:

| Variable | Default |
|----------|---------|
| **`NOCKCHAIN_BIN`** | `nockchain` |
| **`NOCKCHAIN_MINER_BIN`** | `zk-pow-mine` |
| **`NOCKCHAIN_WALLET_BIN`** | `nockchain-wallet` |

## Make **`nockville`** use this snapshot

**Checkout root:** the **`nockville`** binary still tries to locate the repo (by walking **`cwd`** / the executable until it sees **`scripts/setup_prefunded_fakenet.sh`**) only so **`nockville/bundled_snapshot`** can sit next to **`nockville/`**, and error messages can reference **`scripts/`**. That layout is **not required** when you distribute a built binary.

The CLI picks a **snapshot root** in this order:

1. **`$BOOTSTRAP_STATE_DIR/snapshot`** if that directory has **`state.jam`**, legacy **`checkpoints/`**, *or* **`wallets/treasury` + `treasury.address`**
2. Otherwise **`NOCKVILLE_BUNDLED_SNAPSHOT_DIR`** if set and that path is an existing directory, else **`bundled_snapshot/`** next to the resolved checkout/search root (**`cwd`/ancestors** typically has no such folder once you **`cargo install`** the CLI elsewhere)
3. Otherwise it **unpacks the snapshot baked into the binary at build time** into **`$BOOTSTRAP_STATE_DIR/snapshot`** (embedded via **`include_dir`** from **`bundled_snapshot/`** beside the **`cli`** crate — so whoever builds the release must have that tree populated). After the first unpack, step (1) applies on later runs.

So you have two common flows.

### A — Use the bootstrap output in place (same machine, default **`BOOTSTRAP_STATE_DIR`**)

1. Run **`./scripts/setup_prefunded_fakenet.sh`** (leave **`BOOTSTRAP_STATE_DIR`** unset or set it explicitly to the same path).
2. Build and run **`nockville`** from **`nockville/`** without moving files. It will load **`$BOOTSTRAP_STATE_DIR/snapshot`** automatically.

### B — Freeze into the repo’s bundled snapshot (for sharing or “default” prefund)

After a successful bootstrap:

```bash
cp -R "$BOOTSTRAP_STATE_DIR/snapshot/state.jam" \
      "$BOOTSTRAP_STATE_DIR/snapshot/wallets" \
      "$BOOTSTRAP_STATE_DIR/snapshot/manifest.toml" \
      bundled_snapshot/
```

(From repo root; adjust paths if **`BOOTSTRAP_STATE_DIR`** is customized.) See **`../bundled_snapshot/README.md`** for layout.

Then **`nockville`** uses **`bundled_snapshot/`** when **`BOOTSTRAP_STATE_DIR/snapshot/`** is missing or empty **and** you run from a checkout — or the **same tree** is compiled into the binary for installs that have no **`bundled_snapshot/`** on disk (see step 3 in the list above).

### C — Point **`nockville`** at an arbitrary snapshot directory

Set **`NOCKVILLE_BUNDLED_SNAPSHOT_DIR`** to a directory that contains **`state.jam`** (or legacy **`checkpoints/`**) and **`wallets/`** in the usual shape. **`nockville`** uses that path when (1) does not apply and that directory exists — before falling back to the **embedded** snapshot (step 3 above).

## Migrate a legacy snapshot

The bundled snapshot has already been migrated. For a custom snapshot that contains only rotating node checkpoints, 0.1.17 can load the balances but reset the mining parameters during its kernel upgrade. To preserve that chain, start Nockville from a working copy of the legacy snapshot and let a fresh fakenet validate its blocks. With the source node on its default ports, run the following in a second shell from the checkout.

```bash
source_state="${BOOTSTRAP_STATE_DIR:-$PWD/.nockville}"
peer=$(cat "$source_state/runtime/node/.nockchain_identity.peerid")
replica=$(mktemp -d)
cd "$replica"
nockchain --fakenet --no-default-peers --allow-unauthenticated-private-grpc \
  --bind /ip4/127.0.0.1/udp/13006/quic-v1 \
  --bind-private-grpc-port 15555 --bind-public-grpc-addr 127.0.0.1:15556 \
  --force-peer "/ip4/127.0.0.1/udp/3006/quic-v1/p2p/$peer"
```

When the replica logs that it has validated the original tip height and block ID, stop the replica with Ctrl+C. From the same directory, export its state.

```bash
nockchain --fakenet --allow-unauthenticated-private-grpc --export-state-jam "$PWD/state.jam"
```

Place that `state.jam` beside the working copy’s `wallets/` directory and relaunch Nockville with that snapshot. The launcher can restore the legacy wallet checkpoint slots directly.

## Security

**`seedphrases.tsv`**, **`*.seedphrase`**, and **`*.master-zprv.txt`** are **dev-only fakenet secrets**. Do not reuse on mainnet or publish them.
