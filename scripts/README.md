# Bootstrap (prefunded fakenet snapshot)

This folder is **separate from the Rust CLI**. It only generates a **frozen snapshot** — checkpoints + funded wallets — using **`nockchain`** and **`nockchain-wallet`**. The **`nockville`** binary does not run this script; it **consumes** whatever snapshot you point it at (see below).

## Prerequisites

You need **`nockchain`** and **`nockchain-wallet`** on **`PATH`**, or **`NOCKCHAIN_BIN`** / **`NOCKCHAIN_WALLET_BIN`** pointing at them. For **`nockville`**, **`nockchain`** is the **only** chain binary: it is started once as the node and again as the **miner** (`--mine`); there is no separate miner/prover executable in this project.

**Recommended:** install published binaries (no Nockchain checkout or local build). For bootstrap you need **both** binaries — use **`--wallet`**:

```bash
./scripts/install_nockchain_release.sh --wallet
export PATH="$HOME/.nockville/bin:$PATH"
# or: export NOCKCHAIN_BIN=… NOCKCHAIN_WALLET_BIN=…
```

(**`nockville`** alone only needs **`nockchain`** — run the same script **without** **`--wallet`** for that.)

See **[`install_nockchain_release.sh`](install_nockchain_release.sh)** (`--help` for options) and **[nockchain releases](https://github.com/nockchain/nockchain/releases)** (`NOCKCHAIN_RELEASE_TAG` pins a build tag if you do not want **`latest`**).

Verify before bootstrap: `nockchain --version` and `nockchain-wallet --help | grep fakenet` (the wallet must accept **`--fakenet`**).

**Optional — build from source:** only if you maintain a **nockchain** checkout; then `make install-nockchain`, `make install-nockchain-wallet`, and ensure **`~/.cargo/bin`** (or your install prefix) is on **`PATH`**.

Optional: read the repo root **`../README.md`** for how **`nockville`** is built and how ports / Envoy work.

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
| **`snapshot/checkpoints/`** | Frozen chain state to ship or copy |
| **`snapshot/wallets/`** | Treasury + funded wallets + `treasury.address`, `seedphrases.tsv`, etc. |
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
| **`NOCKVILLE_MINER_PEER`** | same as **`NOCKVILLE_NODE_BIND`** |

Override the bootstrap state directory:

| Variable | Meaning |
|----------|--------|
| **`BOOTSTRAP_STATE_DIR`** | Defaults to **`<repo>/.nockville/`** if unset |

Binaries:

| Variable | Default |
|----------|---------|
| **`NOCKCHAIN_BIN`** | `nockchain` |
| **`NOCKCHAIN_WALLET_BIN`** | `nockchain-wallet` |

## Make **`nockville`** use this snapshot

**Checkout root:** the **`nockville`** binary still tries to locate the repo (by walking **`cwd`** / the executable until it sees **`scripts/setup_prefunded_fakenet.sh`**) only so **`nockville/bundled_snapshot`** can sit next to **`nockville/`**, and error messages can reference **`scripts/`**. That layout is **not required** when you distribute a built binary.

The CLI picks a **snapshot root** in this order:

1. **`$BOOTSTRAP_STATE_DIR/snapshot`** if that directory has nonempty **`checkpoints/`** *or* **`wallets/treasury` + `treasury.address`**
2. Otherwise **`NOCKVILLE_BUNDLED_SNAPSHOT_DIR`** if set and that path is an existing directory, else **`bundled_snapshot/`** next to the resolved checkout/search root (**`cwd`/ancestors** typically has no such folder once you **`cargo install`** the CLI elsewhere)
3. Otherwise it **unpacks the snapshot baked into the binary at build time** into **`$BOOTSTRAP_STATE_DIR/snapshot`** (embedded via **`include_dir`** from **`bundled_snapshot/`** beside the **`cli`** crate — so whoever builds the release must have that tree populated). After the first unpack, step (1) applies on later runs.

So you have two common flows.

### A — Use the bootstrap output in place (same machine, default **`BOOTSTRAP_STATE_DIR`**)

1. Run **`./scripts/setup_prefunded_fakenet.sh`** (leave **`BOOTSTRAP_STATE_DIR`** unset or set it explicitly to the same path).
2. Build and run **`nockville`** from **`nockville/`** without moving files. It will load **`$BOOTSTRAP_STATE_DIR/snapshot`** automatically.

### B — Freeze into the repo’s bundled snapshot (for sharing or “default” prefund)

After a successful bootstrap:

```bash
cp -R "$BOOTSTRAP_STATE_DIR/snapshot/checkpoints" \
      "$BOOTSTRAP_STATE_DIR/snapshot/wallets" \
      "$BOOTSTRAP_STATE_DIR/snapshot/manifest.toml" \
      bundled_snapshot/
```

(From repo root; adjust paths if **`BOOTSTRAP_STATE_DIR`** is customized.) See **`../bundled_snapshot/README.md`** for layout.

Then **`nockville`** uses **`bundled_snapshot/`** when **`BOOTSTRAP_STATE_DIR/snapshot/`** is missing or empty **and** you run from a checkout — or the **same tree** is compiled into the binary for installs that have no **`bundled_snapshot/`** on disk (see step 3 in the list above).

### C — Point **`nockville`** at an arbitrary snapshot directory

Set **`NOCKVILLE_BUNDLED_SNAPSHOT_DIR`** to a directory that contains **`checkpoints/`** and **`wallets/`** in the usual shape. **`nockville`** uses that path when (1) does not apply and that directory exists — before falling back to the **embedded** snapshot (step 3 above).

## Security

**`seedphrases.tsv`**, **`*.seedphrase`**, and **`*.master-zprv.txt`** are **dev-only fakenet secrets**. Do not reuse on mainnet or publish them.
