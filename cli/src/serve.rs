//! Start a prefunded fakenet node + miner from bundled or bootstrapped snapshot; Envoy bridges gRPC-Web for browsers.

use std::fmt;
use std::fs::{self, File};
use std::io;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};

use crate::grpc_web::GrpcWebConfig;
use crate::paths::{default_bootstrap_state_dir, effective_snapshot_root, is_nonempty_dir};

/// Network + binaries (CLI / env-backed defaults assembled when parsing arguments).
#[derive(Debug, Clone)]
pub struct ListenConfig {
    pub grpc_public: String,
    pub grpc_private_port: u16,
    pub bind: String,
    pub miner_bin: PathBuf,
    pub wallet_bin: PathBuf,
    pub nockchain_bin: PathBuf,
}

#[derive(Debug, Clone)]
struct RunConfig {
    data_root: PathBuf,
    grpc_public: String,
    grpc_private_port: u16,
    bind: String,
    nockchain_bin: PathBuf,
    miner_bin: PathBuf,
    wallet_bin: PathBuf,
}

fn run_config_from_listen(nv_root: &Path, listen: ListenConfig) -> RunConfig {
    RunConfig {
        data_root: default_bootstrap_state_dir(nv_root),
        grpc_public: listen.grpc_public,
        grpc_private_port: listen.grpc_private_port,
        bind: listen.bind,
        nockchain_bin: listen.nockchain_bin,
        miner_bin: listen.miner_bin,
        wallet_bin: listen.wallet_bin,
    }
}

#[derive(Debug)]
pub enum ServeFailed {
    Io(io::Error),
    Msg(String),
}

impl fmt::Display for ServeFailed {
    fn fmt(&self, f: &mut fmt::Formatter<'_>) -> fmt::Result {
        match self {
            ServeFailed::Io(e) => write!(f, "{e}"),
            ServeFailed::Msg(s) => f.write_str(s),
        }
    }
}

impl std::error::Error for ServeFailed {
    fn source(&self) -> Option<&(dyn std::error::Error + 'static)> {
        match self {
            ServeFailed::Io(e) => Some(e),
            ServeFailed::Msg(_) => None,
        }
    }
}

impl From<io::Error> for ServeFailed {
    fn from(value: io::Error) -> Self {
        ServeFailed::Io(value)
    }
}

struct Started {
    node_holder: Arc<Mutex<Option<Child>>>,
    miner_holder: Arc<Mutex<Option<Child>>>,
    snapshot: PathBuf,
    data_root: PathBuf,
    log_dir: PathBuf,
    grpc_public: String,
    grpc_private_port: u16,
}

#[derive(Debug)]
enum WalletMode {
    CopyFrom(PathBuf),
    UseExisting,
}

fn resolve_checkpoint_src(
    boot_base: &Path,
    data_root: &Path,
    nv_root: &Path,
) -> Result<PathBuf, ServeFailed> {
    let from_snap = boot_base.join("checkpoints");
    if is_nonempty_dir(&from_snap)? {
        return Ok(from_snap);
    }
    let from_runtime = data_root.join("runtime/node/.data.nockchain/checkpoints");
    if is_nonempty_dir(&from_runtime)? {
        eprintln!(
            "[nockville] Using existing node checkpoints under runtime (no populated {}/checkpoints).",
            boot_base.display(),
        );
        eprintln!(
            "[nockville] For a reproducible prefunded snapshot, run {}/scripts/setup_prefunded_fakenet.sh and copy outputs into bundled_snapshot/.",
            nv_root.display()
        );
        return Ok(from_runtime);
    }
    Err(ServeFailed::Msg(format!(
        "no checkpoints found.\n  Expected either {} from bootstrap,\n  or {} after a prior node run.\n  Build a snapshot with {}/scripts/setup_prefunded_fakenet.sh.",
        from_snap.display(),
        from_runtime.display(),
        nv_root.display(),
    )))
}

fn resolve_wallet_mode(
    boot_base: &Path,
    data_root: &Path,
    nv_root: &Path,
) -> Result<WalletMode, ServeFailed> {
    let sw = boot_base.join("wallets");
    let live = data_root.join("wallets");
    if sw.join("treasury.address").is_file() && sw.join("treasury").is_dir() {
        if live.is_dir() && fs::canonicalize(&sw)? == fs::canonicalize(&live)? {
            return Ok(WalletMode::UseExisting);
        }
        return Ok(WalletMode::CopyFrom(sw));
    }
    if live.join("treasury.address").is_file() && live.join("treasury").is_dir() {
        eprintln!(
            "[nockville] Using {} ({} not present).",
            live.display(),
            sw.display()
        );
        return Ok(WalletMode::UseExisting);
    }
    Err(ServeFailed::Msg(format!(
        "missing treasury wallet and treasury.address.\n  Need `{}/treasury` (+ treasury.address) under the snapshot tree\n  Re-run {}/scripts/setup_prefunded_fakenet.sh.",
        sw.display(),
        nv_root.display(),
    )))
}

/// Materialize the wallet homes so ordinary native wallet commands work on first use.
fn restore_wallets(root: &Path, binary: &Path) -> Result<(), ServeFailed> {
    for entry in fs::read_dir(root)? {
        let home = entry?.path();
        if !home.is_dir() {
            continue;
        }
        let data = home.join("wallet/wallet");
        if data.join("pma").is_dir() || data.join("event-log.sqlite3").is_file() {
            continue;
        }
        let state = home.join("state.jam");
        if !state.is_file() {
            if !data.join("checkpoints").is_dir() {
                continue;
            }
            crate::snapshot::export_legacy(&data.join("checkpoints"), &state)?;
        }
        // PMA records absolute recovery paths. Import at the final location,
        // retaining the legacy wallet until the new wallet opens successfully.
        let backup = home.join("wallet/legacy-backup");
        let has_legacy = data.is_dir();
        if has_legacy {
            fs::rename(&data, &backup)?;
        }
        let result = Command::new(binary)
            .env("NOCKAPP_HOME", fs::canonicalize(&home)?)
            .args(["--fakenet", "--new", "--state-jam"])
            .arg(&state)
            .arg("list-master-addresses")
            .stdout(Stdio::null())
            .status();
        if !result.as_ref().is_ok_and(|status| status.success()) {
            rm_rf(&data)?;
            if has_legacy {
                fs::rename(backup, data)?;
            }
            return Err(ServeFailed::Msg(format!(
                "restore {} using {}: {}",
                home.display(),
                binary.display(),
                match result {
                    Ok(status) => status.to_string(),
                    Err(e) => e.to_string(),
                }
            )));
        }
        if has_legacy {
            rm_rf(&backup)?;
        }
    }
    Ok(())
}

fn start(nv_root: &Path, cfg: RunConfig) -> Result<Started, ServeFailed> {
    let data_root = cfg.data_root.clone();
    let boot_base = effective_snapshot_root(nv_root)?;

    let wallet_mode = resolve_wallet_mode(&boot_base, &data_root, nv_root)?;

    let runtime = data_root.join("runtime");
    let node_dir = runtime.join("node");
    let miner_dir = runtime.join("miner");
    let log_dir = data_root.join("logs");
    let state_wallets = data_root.join("wallets");

    fs::create_dir_all(&miner_dir)?;
    fs::create_dir_all(&log_dir)?;

    fs::create_dir_all(&node_dir)?;
    let mut state = boot_base.join("state.jam");
    if !state.is_file() {
        let src = resolve_checkpoint_src(&boot_base, &data_root, nv_root)?;
        eprintln!(
            "[nockville] Legacy node checkpoint. Upstream can reset fakenet mining settings on import. See the legacy snapshot migration in scripts/README.md."
        );
        state = node_dir.join("bootstrap.jam");
        crate::snapshot::export_legacy(&src, &state)?;
    }

    match wallet_mode {
        WalletMode::CopyFrom(sw) => {
            rm_rf(&state_wallets)?;
            copy_dir_all(&sw, &state_wallets)?;
        }
        WalletMode::UseExisting => {}
    }

    restore_wallets(&state_wallets, &cfg.wallet_bin)?;

    let treasury_addr_file = state_wallets.join("treasury.address");
    if !treasury_addr_file.is_file() {
        return Err(ServeFailed::Msg(format!(
            "expected treasury.address under {}",
            state_wallets.display()
        )));
    }

    let treasury_address = trim_addr(&fs::read_to_string(&treasury_addr_file)?);

    println!("Starting prefunded fakenet from {}", state.display());

    let node_log = File::create(log_dir.join("node.log"))?;
    let node_log_err = node_log.try_clone()?;
    let mut node_cmd = Command::new(&cfg.nockchain_bin);
    node_cmd
        .current_dir(&node_dir)
        .arg("--fakenet")
        .args(["--ephemeral", "--new", "--state-jam"])
        .arg(fs::canonicalize(&state)?)
        .arg("--allow-unauthenticated-private-grpc")
        .arg("--no-default-peers")
        .arg("--bind-public-grpc-addr")
        .arg(&cfg.grpc_public)
        .arg("--bind-private-grpc-port")
        .arg(cfg.grpc_private_port.to_string())
        .arg("--bind")
        .arg(&cfg.bind)
        .stdin(Stdio::null())
        .stdout(node_log)
        .stderr(node_log_err);

    let miner_log = File::create(log_dir.join("miner.log"))?;
    let miner_log_err = miner_log.try_clone()?;
    let mut node = node_cmd.spawn().map_err(|e| {
        ServeFailed::Msg(format!(
            "spawn node (ensure `{}` is built and on PATH): {e}",
            cfg.nockchain_bin.display(),
        ))
    })?;

    let miner = Command::new(&cfg.miner_bin)
        .current_dir(&miner_dir)
        .arg("--node-addr")
        .arg(format!("http://127.0.0.1:{}", cfg.grpc_private_port))
        .arg("--mining-pkh")
        .arg(&treasury_address)
        .args(["--num-threads", "1", "--reconnect-max-attempts", "60"])
        .stdin(Stdio::null())
        .stdout(miner_log)
        .stderr(miner_log_err)
        .spawn()
        .map_err(|e| {
            let _ = node.kill();
            let _ = node.wait();
            ServeFailed::Msg(format!("spawn miner {}: {e}", cfg.miner_bin.display()))
        })?;

    let node_holder: Arc<Mutex<Option<Child>>> = Arc::new(Mutex::new(Some(node)));
    let miner_holder: Arc<Mutex<Option<Child>>> = Arc::new(Mutex::new(Some(miner)));

    Ok(Started {
        node_holder,
        miner_holder,
        snapshot: boot_base,
        data_root,
        log_dir,
        grpc_public: cfg.grpc_public,
        grpc_private_port: cfg.grpc_private_port,
    })
}

fn install_shutdown_handler(started: &Started, envoy: Option<Arc<Mutex<Option<Child>>>>) {
    let nh = Arc::clone(&started.node_holder);
    let mh = Arc::clone(&started.miner_holder);
    let eh = envoy.clone();
    if ctrlc::set_handler(move || {
        if let Some(ref h) = eh {
            kill_optional_child(h);
        }
        kill_optional_child(&mh);
        kill_optional_child(&nh);
        std::process::exit(if cfg!(unix) { 130 } else { 1 });
    })
    .is_err()
    {
        eprintln!("warning: could not install Ctrl+C handler; child processes may linger");
    }
}

fn print_run_banner(s: &Started, grpc_web_url: Option<&str>) {
    println!();
    match grpc_web_url {
        Some(url) => {
            println!("Browser wallet URL (gRPC-Web): {url}");
            println!("  Point Iris at this URL (use http:// for localhost).");
            println!("Native public gRPC (node): {}", s.grpc_public);
        }
        None => {
            println!("Public gRPC: {}", s.grpc_public);
            println!(
                "  (--no-grpc-web: no Envoy; browser wallets expect gRPC-Web on a separate proxy.)"
            );
        }
    }
    println!(
        "Private wallet gRPC port: {} (CLI wallet `--client private --private-grpc-server-port`).",
        s.grpc_private_port
    );
    println!("Data: {}", s.data_root.display());
    println!("Logs: {}", s.log_dir.display());
    println!(
        "{}",
        if grpc_web_url.is_some() {
            "Ctrl+C stops Envoy, miner, and node."
        } else {
            "Ctrl+C stops miner and node."
        }
    );
}

fn wait_node(
    started: Started,
    envoy: Option<Arc<Mutex<Option<Child>>>>,
) -> Result<(), ServeFailed> {
    let (name, status) = loop {
        if let Some(status) = unwrap_poison(started.node_holder.lock())
            .as_mut()
            .expect("node child present")
            .try_wait()?
        {
            break ("node", status);
        }
        if let Some(status) = unwrap_poison(started.miner_holder.lock())
            .as_mut()
            .expect("miner child present")
            .try_wait()?
        {
            break ("miner", status);
        }
        std::thread::sleep(std::time::Duration::from_millis(250));
    };

    if let Some(ref h) = envoy {
        kill_optional_child(h);
    }
    kill_optional_child(&started.miner_holder);
    kill_optional_child(&started.node_holder);

    if name == "node" && status.success() {
        Ok(())
    } else {
        Err(ServeFailed::Msg(format!(
            "{name} exited with status {}",
            status
        )))
    }
}

pub fn run(
    nv_root: &Path,
    listen: ListenConfig,
    envoy_cfg: Option<GrpcWebConfig>,
) -> Result<(), ServeFailed> {
    let cfg = run_config_from_listen(nv_root, listen);
    let started = start(nv_root, cfg)?;

    let (envoy_holder, grpc_web_print) = if let Some(sidecar_cfg) = envoy_cfg {
        let url = crate::grpc_web::http_url_for_listen(&sidecar_cfg.listen);
        let holder = crate::grpc_web::spawn_envoy_sidecar(
            &started.log_dir,
            &started.grpc_public,
            sidecar_cfg,
        )
        .map_err(|e| {
            kill_optional_child(&started.node_holder);
            kill_optional_child(&started.miner_holder);
            e
        })?;
        (Some(holder), Some(url))
    } else {
        (None, None)
    };

    install_shutdown_handler(&started, envoy_holder.clone());

    println!("snapshot: {}", started.snapshot.display());
    print_run_banner(&started, grpc_web_print.as_deref());

    wait_node(started, envoy_holder)
}

fn unwrap_poison<T>(r: Result<T, std::sync::PoisonError<T>>) -> T {
    r.unwrap_or_else(|e| e.into_inner())
}

fn kill_optional_child(slot: &Mutex<Option<Child>>) {
    if let Ok(mut g) = slot.lock() {
        if let Some(mut c) = g.take() {
            let _ = c.kill();
            let _ = c.wait();
        }
    }
}

fn trim_addr(s: &str) -> String {
    let t = s.trim();
    t.lines().next().unwrap_or(t).trim().to_owned()
}

fn rm_rf(path: &Path) -> io::Result<()> {
    match fs::metadata(path) {
        Ok(m) => {
            if m.is_dir() {
                fs::remove_dir_all(path)?;
            } else {
                fs::remove_file(path)?;
            }
            Ok(())
        }
        Err(e) if e.kind() == io::ErrorKind::NotFound => Ok(()),
        Err(e) => Err(e),
    }
}

fn copy_dir_all(src: &Path, dst: &Path) -> io::Result<()> {
    fs::create_dir_all(dst)?;
    for ent in fs::read_dir(src)? {
        let ent = ent?;
        let tp = ent.path();
        let name = ent.file_name();
        let dst_p = dst.join(name);
        if tp.is_dir() {
            copy_dir_all(&tp, &dst_p)?;
        } else if let Some(parent) = dst_p.parent() {
            fs::create_dir_all(parent)?;
            fs::copy(&tp, &dst_p)?;
        }
    }
    Ok(())
}
