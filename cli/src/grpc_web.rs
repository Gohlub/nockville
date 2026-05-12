//! Envoy sidecar: gRPC-Web (browser WASM) → native public gRPC.
//! Template: `../../dev/envoy.grpc-web.yaml` (placeholders __NOCKVILLE_*__).

use std::fs;
use std::path::{Path, PathBuf};
use std::process::{Child, Command, Stdio};
use std::sync::{Arc, Mutex};

use crate::serve::ServeFailed;

const ENVOY_TEMPLATE: &str = include_str!(concat!(
    env!("CARGO_MANIFEST_DIR"),
    "/../dev/envoy.grpc-web.yaml"
));

#[derive(Clone, Debug)]
pub struct GrpcWebConfig {
    pub envoy_bin: PathBuf,
    /// `host:port` where Envoy listens for gRPC-Web (e.g. `127.0.0.1:8080`).
    pub listen: String,
}

pub fn render_config(
    listen_host: &str,
    listen_port: u16,
    upstream_host: &str,
    upstream_port: u16,
) -> Result<String, ServeFailed> {
    let mut y = ENVOY_TEMPLATE.to_string();
    replace_token(&mut y, "__NOCKVILLE_LISTEN_HOST__", listen_host)?;
    replace_token(&mut y, "__NOCKVILLE_LISTEN_PORT__", &listen_port.to_string())?;
    replace_token(&mut y, "__NOCKVILLE_UPSTREAM_HOST__", upstream_host)?;
    replace_token(&mut y, "__NOCKVILLE_UPSTREAM_PORT__", &upstream_port.to_string())?;
    Ok(y)
}

fn replace_token(s: &mut String, needle: &str, value: &str) -> Result<(), ServeFailed> {
    let n = s.matches(needle).count();
    if n != 1 {
        return Err(ServeFailed::Msg(format!(
            "internal Envoy template mismatch: `{needle}` x{n} (expect 1)"
        )));
    }
    *s = s.replace(needle, value);
    Ok(())
}

/// If `grpc_public_bind` uses `0.0.0.0`, Envoy must dial loopback.
fn upstream_endpoint(grpc_public_bind: &str) -> Result<(String, u16), ServeFailed> {
    let (host, port_s) = grpc_public_bind
        .rsplit_once(':')
        .ok_or_else(|| ServeFailed::Msg(format!(
            "invalid NOCKVILLE_PUBLIC_GRPC_ADDR (expect host:port): {grpc_public_bind:?}",
        )))?;
    let port: u16 = port_s.trim().parse().map_err(|_| {
        ServeFailed::Msg(format!("invalid gRPC port in `{grpc_public_bind}`"))
    })?;
    let host = host.trim();
    let dial_host = match host {
        "0.0.0.0" | "::" => "127.0.0.1".into(),
        h if h.starts_with('[') && h.ends_with(']') => h.trim_matches(&['[', ']']).to_string(),
        h => h.to_string(),
    };
    Ok((dial_host, port))
}

fn parse_listen(addr: &str) -> Result<(String, u16), ServeFailed> {
    upstream_endpoint(addr) // same host:port shape
}

pub(crate) fn spawn_envoy_sidecar(
    log_dir: &Path,
    grpc_public_bind: &str,
    cfg: GrpcWebConfig,
) -> Result<Arc<Mutex<Option<Child>>>, ServeFailed> {
    let (upstream_host, upstream_port) = upstream_endpoint(grpc_public_bind)?;
    let (listen_host, listen_port) = parse_listen(&cfg.listen)?;
    let yaml = render_config(
        &listen_host,
        listen_port,
        &upstream_host,
        upstream_port,
    )?;
    let config_path = log_dir.join("envoy.grpc-web.runtime.yaml");
    fs::write(&config_path, &yaml)?;

    let child = Command::new(&cfg.envoy_bin)
        .arg("-c")
        .arg(&config_path)
        .stdin(Stdio::null())
        .stderr(Stdio::inherit())
        .stdout(Stdio::null())
        .spawn()
        .map_err(|e| {
            ServeFailed::Msg(format!(
                "spawn `{}` (install Envoy — brew/apt — or fix `PATH` / `ENVOY_BIN`): {e}",
                cfg.envoy_bin.display(),
            ))
        })?;

    let holder: Arc<Mutex<Option<Child>>> = Arc::new(Mutex::new(Some(child)));
    Ok(holder)
}

/// For banner: prepend http if no scheme (`GrpcClient` / Iris expect a URL).
pub(crate) fn http_url_for_listen(listen: &str) -> String {
    if listen.contains("://") {
        listen.to_string()
    } else {
        format!("http://{listen}")
    }
}
