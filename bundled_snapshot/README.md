# Bundled prefunded snapshot

To **create** this tree from scratch, follow **[`scripts/README.md`](../scripts/README.md)** (bootstrap prerequisites, env vars, and how **`nockville`** chooses **`snapshot/`** vs **`bundled_snapshot/`**).

**`nockville`** loads this directory (unless **`BOOTSTRAP_STATE_DIR/snapshot`** already has checkpoints or treasury wallets from bootstrap).

Expected layout:

```
bundled_snapshot/
  state.jam             # Nockchain 0.1.17 portable export at height 36
  wallets/              # treasury + funded wallets (treasury.address, seedphrases.tsv, …)
  manifest.toml         # optional; written by setup_prefunded_fakenet
```

## Refresh from bootstrap

After **`./scripts/setup_prefunded_fakenet.sh`** completes:

```bash
cp -R .nockville/snapshot/state.jam .nockville/snapshot/wallets .nockville/snapshot/manifest.toml bundled_snapshot/
```

The launcher imports the portable node and wallet states into the runtime directory. The bundled chain was migrated by replaying the original 36 blocks on a fresh 0.1.17 fakenet. All ten funded wallet addresses retain 500 NOCK each.

You can ship **`bundled_snapshot/`** via release artifacts instead of committing large checkpoints.

## Wallet URL

**`nockville`** listens for **gRPC-Web** on **`127.0.0.1:8080`** by default (override with **`--grpc-web-listen`** or **`NOCKVILLE_GRPC_WEB_LISTEN`**). Point Iris at that URL (**`http://`** for localhost).

If you change **`--grpc-public`**, Envoy still targets that bind automatically.
