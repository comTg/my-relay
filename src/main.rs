use std::path::{Path, PathBuf};

use anyhow::{Context, Result, bail};
use clap::{Parser, Subcommand};
use my_relay::{Relay, config::Config};
use tracing_subscriber::{EnvFilter, prelude::*};

/// A personal iroh relay (fork of baocode-dev/relay).
#[derive(Parser)]
#[command(version)]
struct Cli {
    #[command(subcommand)]
    command: Option<Command>,
    /// The configuration file (see deploy/relay.toml, deploy/relay-ip.toml).
    #[arg(long, short)]
    config: Option<PathBuf>,
    /// Plain HTTP on 127.0.0.1, everyone admitted, no QUIC address
    /// discovery: for trying things out on one machine.
    #[arg(long)]
    dev: bool,
    /// The port for --dev.
    #[arg(long, default_value_t = 3340)]
    dev_port: u16,
}

#[derive(Subcommand)]
enum Command {
    /// Writes a self-signed cert.pem and key.pem, for a relay reached by IP
    /// (no domain, so no Let's Encrypt). Clients must trust cert.pem as a
    /// root (iroh: `CaTlsConfig::custom_roots`).
    Cert {
        /// What the certificate is for: the VPS's IP (or a name), one or more.
        #[arg(required = true)]
        names: Vec<String>,
        /// The directory to write into.
        #[arg(long, default_value = ".")]
        out: PathBuf,
    },
}

#[tokio::main]
async fn main() -> Result<()> {
    tracing_subscriber::registry()
        // No colour codes in journald, so the logs can be grepped.
        .with(
            tracing_subscriber::fmt::layer()
                .with_writer(std::io::stderr)
                .with_ansi(std::io::IsTerminal::is_terminal(&std::io::stderr())),
        )
        .with(EnvFilter::try_from_default_env().unwrap_or_else(|_| EnvFilter::new("info")))
        .init();
    let _ = rustls::crypto::ring::default_provider().install_default();

    let cli = Cli::parse();
    if let Some(Command::Cert { names, out }) = cli.command {
        return write_cert(names, &out);
    }
    let config = match (&cli.config, cli.dev) {
        (_, true) => Config::dev(cli.dev_port),
        (Some(path), false) => Config::read(path)?,
        (None, false) => bail!("--config <file> or --dev"),
    };
    let path = if cli.dev { None } else { cli.config.clone() };
    let mut relay = Relay::spawn(config, path).await?;
    tokio::select! {
        biased;
        _ = shutdown_signal() => tracing::info!("stopping"),
        _ = relay.join() => bail!("the relay stopped on its own"),
    }
    relay.shutdown().await;
    Ok(())
}

/// `my-relay cert`: never overwrites, since clients already trust the old one.
fn write_cert(names: Vec<String>, out: &Path) -> Result<()> {
    let cert_path = out.join("cert.pem");
    let key_path = out.join("key.pem");
    for path in [&cert_path, &key_path] {
        if path.exists() {
            bail!(
                "{} exists; clients trust the certificate there, remove it first to replace it",
                path.display()
            );
        }
    }
    let rcgen::CertifiedKey { cert, signing_key } =
        rcgen::generate_simple_self_signed(names.clone()).context("making the certificate")?;
    std::fs::create_dir_all(out).with_context(|| format!("creating {}", out.display()))?;
    write_private(&key_path, signing_key.serialize_pem().as_bytes())?;
    std::fs::write(&cert_path, cert.pem())
        .with_context(|| format!("writing {}", cert_path.display()))?;
    println!("wrote {} and {}", cert_path.display(), key_path.display());
    println!(
        "for: {}. Give cert.pem to every client as a trusted root.",
        names.join(", ")
    );
    Ok(())
}

/// Readable by its owner alone.
fn write_private(path: &Path, bytes: &[u8]) -> Result<()> {
    use std::io::Write;
    let mut options = std::fs::OpenOptions::new();
    options.write(true).create_new(true);
    #[cfg(unix)]
    {
        use std::os::unix::fs::OpenOptionsExt;
        options.mode(0o600);
    }
    options
        .open(path)
        .and_then(|mut file| file.write_all(bytes))
        .with_context(|| format!("writing {}", path.display()))
}

async fn shutdown_signal() {
    #[cfg(unix)]
    {
        use tokio::signal::unix::{SignalKind, signal};
        let mut term = signal(SignalKind::terminate()).expect("SIGTERM");
        tokio::select! {
            _ = tokio::signal::ctrl_c() => {}
            _ = term.recv() => {}
        }
    }
    #[cfg(not(unix))]
    let _ = tokio::signal::ctrl_c().await;
}
