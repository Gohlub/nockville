# Nockville

Run a **small local Nockchain fakenet** with a bundled prefund, along with gRPC-Web client. 

---

## Get started

1. **Install the runtime.** Install Git, rustup, Make, Clang/LLVM, CMake, protoc and Envoy. On Linux, include the LLVM and libclang development packages. From the repo root, build the pinned Nockchain node, CPU miner and wallet, then put them first on your path.

   ```bash
   ./scripts/install_nockchain_release.sh
   export PATH="$HOME/.nockville/bin:$PATH"
   ```

   The installer builds Nockchain **0.1.17** from commit [ed1edfcc](https://github.com/nockchain/nockchain/commit/ed1edfcc988d1a6846e4dfdb10eff0fd05295ff4). The first build also compiles the Hoon kernels. On its first launch, the node prepares a verifier cache before it opens the gRPC ports. This can take several minutes.

2. **Build the CLI** — from **`nockville/`**:
   ```bash
   cd cli && cargo build --release && cd ..
   ```

3. **Run** — back in the repo root (same folder as step 2, where **`bundled_snapshot/`** lives):
   ```bash
   ./cli/target/release/nockville
   ```

4. **Wallet** — the log line **`Browser wallet URL (gRPC-Web): http://127.0.0.1:8080`** is what Iris should use (**`http://`**, not **`https://`**, for localhost).

---

## What that did (short)

- **Snapshot** loads from **`bundled_snapshot/`** unless a prior bootstrap filled **`BOOTSTRAP_STATE_DIR/snapshot`** (default tree: **`.nockville/`**) — see **New snapshot / bootstrap**.
- **State & logs** go under **`.nockville/`** (overridable with **`BOOTSTRAP_STATE_DIR`**).
- **Stopping** — Ctrl+C tears down Envoy, miner, and node together.

---

## New snapshot / bootstrap

See [the bootstrap guide](scripts/README.md) to mine and export a new snapshot, and [the snapshot guide](bundled_snapshot/README.md) to refresh the bundled tree.

---

## Tweaking ports (optional)

Defaults match upstream fakenet dev ports. **`nockville --help`** lists flags and **`NOCKVILLE_*`** env mirrors (public gRPC, private wallet port, libp2p bind, gRPC-Web listen, **`NOCKCHAIN_BIN`**, **`NOCKCHAIN_MINER_BIN`**, **`NOCKCHAIN_WALLET_BIN`**, **`ENVOY_BIN`**). **`--no-grpc-web`** skips Envoy if you only care about native gRPC.

The standalone miner connects to the node’s private gRPC port on loopback. For an existing launch command, remove `--miner-peer` or `NOCKVILLE_MINER_PEER` and select the port with `--grpc-private-port`. This local fakenet allows unauthenticated loopback clients by default. Set `NOCKCHAIN_PRIVATE_GRPC_AUTH_TOKEN` to a shared token of at least 32 characters to require authentication from the miner and native wallet.

---

## Troubleshooting

If **`nockville`** exits quickly, read **`.nockville/logs/node.log`**. Typical issues: **`nockchain`** or **`envoy`** missing from **`PATH`**, or UDP **3006** / TCP **5555**, **5556**, **8080** already taken. Old env name **`NOCKVILLE_SANDBOX_DIR`** is now **`BOOTSTRAP_STATE_DIR`**.

Secrets in snapshots are **fakenet dev-only** — never reuse on mainnet.

---

## Repo pointers

| Path | |
|------|---|
| `cli/` | `nockville` source |
| `bundled_snapshot/` | Prefund shipped with this repo |
| `scripts/` | Bootstrap + **`install_nockchain_release.sh`** |
| `dev/envoy.grpc-web.yaml` | Template embedded in **`nockville`** (runtime copy under **`.nockville/logs/`**) |
