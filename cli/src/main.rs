//! Local prefunded **fakenet**: load snapshot, node + miner, **Envoy** gRPC-Web for Iris unless `--no-grpc-web`.

mod embedded;
mod grpc_web;
mod paths;
mod serve;
mod snapshot;

use clap::Parser;
use paths::nockville_root_from_exe;
use serve::ListenConfig;
use std::path::PathBuf;
use std::process::ExitCode;

#[derive(Parser)]
#[command(
    name = "nockville",
    author,
    version,
    about = "Local Nockchain fakenet + gRPC-Web URL for Iris (Envoy on by default)."
)]
struct Cli {
    #[command(flatten)]
    listen: ListenArgs,

    /// Do not start Envoy (no gRPC-Web for the browser wallet; native gRPC stays on `--grpc-public`).
    #[arg(long)]
    no_grpc_web: bool,

    /// Envoy executable when gRPC-Web is enabled (`PATH` or **ENVOY_BIN**).
    #[arg(long, env = "ENVOY_BIN", default_value = "envoy")]
    envoy_bin: PathBuf,

    /// `nockchain` node binary (`PATH` or **NOCKCHAIN_BIN**).
    #[arg(long, env = "NOCKCHAIN_BIN", default_value = "nockchain")]
    nockchain_bin: PathBuf,

    /// Standalone CPU miner for the node's private gRPC service.
    #[arg(long, env = "NOCKCHAIN_MINER_BIN", default_value = "zk-pow-mine")]
    miner_bin: PathBuf,

    /// Wallet used to restore native wallet homes from the prefunded snapshot.
    #[arg(long, env = "NOCKCHAIN_WALLET_BIN", default_value = "nockchain-wallet")]
    wallet_bin: PathBuf,
}

#[derive(Parser, Clone)]
struct ListenArgs {
    /// Public explorer gRPC bind (`host:port`); Iris uses gRPC-Web on `--grpc-web-listen`, not this.
    #[arg(
        long,
        env = "NOCKVILLE_PUBLIC_GRPC_ADDR",
        default_value = "127.0.0.1:5556",
        value_name = "HOST:PORT"
    )]
    grpc_public: String,

    /// Wallet private gRPC TCP port on the node (must differ from public gRPC).
    #[arg(long, env = "NOCKVILLE_PRIVATE_GRPC_PORT", default_value_t = 5555)]
    grpc_private_port: u16,

    /// Libp2p bind address for the node.
    #[arg(
        long,
        env = "NOCKVILLE_NODE_BIND",
        default_value = "/ip4/127.0.0.1/udp/3006/quic-v1"
    )]
    bind: String,

    /// Envoy listens here for gRPC-Web (ignored with `--no-grpc-web`).
    #[arg(
        long,
        env = "NOCKVILLE_GRPC_WEB_LISTEN",
        default_value = "127.0.0.1:8080",
        value_name = "HOST:PORT"
    )]
    grpc_web_listen: String,
}

fn main() -> ExitCode {
    let cli = Cli::parse();
    let listen = ListenConfig {
        grpc_public: cli.listen.grpc_public,
        grpc_private_port: cli.listen.grpc_private_port,
        bind: cli.listen.bind,
        miner_bin: cli.miner_bin,
        wallet_bin: cli.wallet_bin,
        nockchain_bin: cli.nockchain_bin,
    };
    let grpc_web = (!cli.no_grpc_web).then_some(grpc_web::GrpcWebConfig {
        envoy_bin: cli.envoy_bin,
        listen: cli.listen.grpc_web_listen,
    });
    let root = nockville_root_from_exe();
    match serve::run(&root, listen, grpc_web) {
        Ok(()) => ExitCode::SUCCESS,
        Err(e) => {
            eprintln!("nockville: {e}");
            ExitCode::from(1)
        }
    }
}
