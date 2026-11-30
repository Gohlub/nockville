//! Embedded copy of `../bundled_snapshot` (materialized under `BOOTSTRAP_STATE_DIR` when needed).

use std::fs;
use std::io;
use std::path::Path;

use include_dir::include_dir;

static BUNDLED_SNAPSHOT: include_dir::Dir<'_> =
    include_dir!("$CARGO_MANIFEST_DIR/../bundled_snapshot");

/// Rewrite `dest` so it matches the tree embedded at build time (`bundled_snapshot/`).
pub fn extract_bundled_snapshot(dest: &Path) -> io::Result<()> {
    if dest.exists() {
        fs::remove_dir_all(dest)?;
    }
    fs::create_dir_all(dest)?;
    BUNDLED_SNAPSHOT.extract(dest)
}
