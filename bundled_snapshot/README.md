# Bundled prefunded snapshot

To **create** this tree from scratch, follow **[`scripts/README.md`](../scripts/README.md)** (bootstrap prerequisites, env vars, and how **`nockville`** chooses **`snapshot/`** vs **`bundled_snapshot/`**).

**`nockville`** loads this directory (unless **`BOOTSTRAP_STATE_DIR/snapshot`** already has checkpoints or treasury wallets from bootstrap).

Expected layout:

```
bundled_snapshot/
  checkpoints/*.chkjam
  wallets/              # treasury + funded wallets (treasury.address, seedphrases.tsv, …)
  manifest.toml         # optional; written by setup_prefunded_fakenet
```

## Refresh from bootstrap

After **`./scripts/setup_prefunded_fakenet.sh`** completes:

```bash
cp -R .nockville/snapshot/checkpoints .nockville/snapshot/wallets .nockville/snapshot/manifest.toml bundled_snapshot/
```

You can ship **`bundled_snapshot/`** via release artifacts instead of committing large checkpoints.

## Wallet URL

**`nockville`** listens for **gRPC-Web** on **`127.0.0.1:8080`** by default (override with **`--grpc-web-listen`** or **`NOCKVILLE_GRPC_WEB_LISTEN`**). Point Iris at that URL (**`http://`** for localhost).

If you change **`--grpc-public`**, Envoy still targets that bind automatically.
