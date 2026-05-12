# Nockville dev wallet secrets (fakenet only)

Treat this directory like **production-grade key material**. Do **not** commit it (bootstrap state under `.nockville/` is gitignored).

## Secrets on disk

- **`seedphrases.tsv`** — one row per wallet: `id`, base58 **address**, **seedphrase** (tab-separated). Includes **treasury** and every **wallet-N** (**Nockchain** funds / `nockchain-wallet`).
- **`treasury.seedphrase`** / **`wallet-N.seedphrase`** — mnemonic, one line each (with **`*.address`**).
- **`treasury.master-zprv.txt`** / **`wallet-N.master-zprv.txt`** — Nockchain **master extended private key** from `show-master-zprv` (import with \`import-keys --key\`; same capability as the seed phrase).

## Index

| id | Nock address | seedphrase file | master zprv file |
| --- | --- | --- | --- |
| treasury | treasury.address | treasury.seedphrase | treasury.master-zprv.txt |
| wallet-1 | wallet-1.address | wallet-1.seedphrase | wallet-1.master-zprv.txt |
| wallet-2 | wallet-2.address | wallet-2.seedphrase | wallet-2.master-zprv.txt |
| wallet-3 | wallet-3.address | wallet-3.seedphrase | wallet-3.master-zprv.txt |
| wallet-4 | wallet-4.address | wallet-4.seedphrase | wallet-4.master-zprv.txt |
| wallet-5 | wallet-5.address | wallet-5.seedphrase | wallet-5.master-zprv.txt |
| wallet-6 | wallet-6.address | wallet-6.seedphrase | wallet-6.master-zprv.txt |
| wallet-7 | wallet-7.address | wallet-7.seedphrase | wallet-7.master-zprv.txt |
| wallet-8 | wallet-8.address | wallet-8.seedphrase | wallet-8.master-zprv.txt |
| wallet-9 | wallet-9.address | wallet-9.seedphrase | wallet-9.master-zprv.txt |
| wallet-10 | wallet-10.address | wallet-10.seedphrase | wallet-10.master-zprv.txt |
