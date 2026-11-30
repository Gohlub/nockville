//! Resolve the `nockville/` tree root (directory that contains `scripts/setup_prefunded_fakenet.sh`).

use std::env;
use std::fs;
use std::io;
use std::path::{Path, PathBuf};

pub fn nockville_root_from_exe() -> PathBuf {
    fn has_marker(dir: &Path) -> bool {
        dir.join("scripts")
            .join("setup_prefunded_fakenet.sh")
            .is_file()
    }

    let mut try_dirs: Vec<PathBuf> = Vec::new();

    if let Ok(exe) = env::current_exe() {
        for anc in exe.ancestors() {
            try_dirs.push(anc.to_path_buf());
        }
    }

    if let Ok(cwd) = env::current_dir() {
        for anc in cwd.ancestors() {
            try_dirs.push(anc.to_path_buf());
        }
    }

    for dir in try_dirs {
        if has_marker(&dir) {
            return dir;
        }
    }

    env::current_dir().expect("current_dir")
}

pub fn default_bootstrap_state_dir(root: &Path) -> PathBuf {
    env::var_os("BOOTSTRAP_STATE_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| root.join(".nockville"))
}

pub fn bundled_snapshot(root: &Path) -> PathBuf {
    env::var_os("NOCKVILLE_BUNDLED_SNAPSHOT_DIR")
        .map(PathBuf::from)
        .unwrap_or_else(|| root.join("bundled_snapshot"))
}

/// True when `path` exists as a directory and has at least one entry.
pub(crate) fn is_nonempty_dir(path: &Path) -> io::Result<bool> {
    if !path.is_dir() {
        return Ok(false);
    }
    Ok(fs::read_dir(path)?.next().is_some())
}

/// Snapshot tree: bootstrap → env/repo `bundled_snapshot` → materialize embedded snapshot.
///
/// Writes under `BOOTSTRAP_STATE_DIR/snapshot` when no checkout-relative bundle exists.
pub fn effective_snapshot_root(nv_root: &Path) -> io::Result<PathBuf> {
    let cand = default_bootstrap_state_dir(nv_root).join("snapshot");
    if cand.is_dir() {
        let ck_ok = is_nonempty_dir(&cand.join("checkpoints")).unwrap_or(false);
        let w = cand.join("wallets");
        let w_ok = w.join("treasury.address").is_file() && w.join("treasury").is_dir();
        if cand.join("state.jam").is_file() || ck_ok || w_ok {
            return Ok(cand);
        }
    }
    let alt = bundled_snapshot(nv_root);
    if alt.is_dir() {
        return Ok(alt);
    }

    eprintln!(
        "[nockville] Unpacking snapshot shipped inside this binary → {}",
        cand.display(),
    );

    crate::embedded::extract_bundled_snapshot(&cand)?;

    Ok(cand)
}
