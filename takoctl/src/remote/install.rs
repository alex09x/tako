// Tako — remote terminal sessions
// Copyright (c) 2026 Alexander Panasenko
// Contact: alex@prod.codes
// Author: https://prod.codes/about/
// Project: https://github.com/alex09x/tako
// SPDX-License-Identifier: MIT

use serde_json::{Value, json};
use sha2::{Digest, Sha256};
use std::{fs, io::Write, path::PathBuf, process::Stdio};
use tako_client::{
    ssh,
    wire::{Result, error},
};

fn sum(data: &[u8]) -> String {
    format!("{:x}", Sha256::digest(data))
}

fn platform(system: &str) -> Result<&'static str> {
    match system {
        "Linux x86_64" => Ok("linux-x86_64"),
        "Linux aarch64" | "Linux arm64" => Ok("linux-arm64"),
        "Darwin arm64" => Ok("macos-arm64"),
        _ => Err("Supported servers: Linux x86_64, Linux arm64 and macOS arm64".into()),
    }
}

fn parse_probe(text: &str) -> Result<Value> {
    let mut lines = text.lines();
    let target = platform(lines.next().unwrap_or(""))?;
    let installed = match (lines.next(), lines.next()) {
        (Some("ready"), None) => true,
        (Some("missing"), None) => false,
        (Some("conflict"), None) => {
            return Err(
                "Incomplete installation in ~/.local/bin. Existing files were left untouched."
                    .into(),
            );
        }
        _ => return Err("Unexpected SSH response. Check remote shell startup output.".into()),
    };
    let pin: Value = serde_json::from_str(include_str!("../../../packaging/remote-tools.json"))
        .map_err(error)?;
    if !pin["platforms"][target].is_object() {
        return Err("Missing host package".into());
    }
    // A file check identifies an installation, never its release. The client
    // negotiates compatibility with the running broker via remote status.
    Ok(json!({
        "target":target, "installed":installed, "availableVersion":pin["version"],
        "version":if installed { Value::Null } else { pin["version"].clone() }
    }))
}

pub fn probe(host: &str) -> Result<Value> {
    let command = r#"sh -c 'set -eu
uname -sm
a="$HOME/.local/bin/tako"
b="$HOME/.local/bin/tako-session"
if test -f "$a" && test -x "$a" && test -f "$b" && test -x "$b"; then
  echo ready
elif test -e "$a" || test -L "$a" || test -e "$b" || test -L "$b"; then
  echo conflict
else
  echo missing
fi'"#;
    let output = ssh(host)?.arg(command).output().map_err(error)?;
    if !output.status.success() {
        let detail = String::from_utf8_lossy(&output.stderr);
        return Err(format!(
            "SSH failed. {}",
            detail.lines().last().unwrap_or("Check host and SSH keys.")
        ));
    }
    parse_probe(std::str::from_utf8(&output.stdout).map_err(error)?)
}

pub fn install(host: &str, files: &[&str]) -> Result<Value> {
    let output = ssh(host)?.arg("uname -sm").output().map_err(error)?;
    if !output.status.success() {
        return Err("SSH platform probe failed".into());
    }
    let target = platform(std::str::from_utf8(output.stdout.trim_ascii()).map_err(error)?)?;
    let (cli, runtime) = match files {
        [] => {
            let exe = std::env::current_exe().map_err(error)?;
            let root = exe.parent().ok_or("no CLI path")?;
            let dir = std::env::var_os("TAKO_REMOTE_PACKAGES")
                .map(PathBuf::from)
                .unwrap_or_else(|| root.join("../Resources/Remote"))
                .join(target);
            (dir.join("tako"), dir.join("tako-session"))
        }
        [a, b] => (PathBuf::from(a), PathBuf::from(b)),
        _ => return Err("supply both target binaries, or neither".into()),
    };
    let program = fs::read(&cli)
        .map_err(|e| format!("{}: {e}; supply a {target} CLI and runtime", cli.display()))?;
    let session = fs::read(&runtime).map_err(error)?;
    let pin: Value = serde_json::from_str(include_str!("../../../packaging/remote-tools.json"))
        .map_err(error)?;
    let digest = sum(&session);
    if pin["platforms"][target]["tako-session"] != digest {
        return Err("runtime hash does not match release pin".into());
    }
    let cli_hash = sum(&program);
    if pin["platforms"][target]["tako"] != cli_hash {
        return Err("server hash does not match release pin".into());
    }
    // Only constant strings and locally computed hex digests enter the remote shell.
    // Upload through private temporary files. Refuse to replace an existing command.
    let remote=ssh(host)?.arg(r#"sh -c 'set -eu; umask 077; mkdir -p "$HOME/.local/bin"; cd "$HOME/.local/bin"; for file in tako tako-session; do if test -e "$file" || test -L "$file"; then echo "Existing $file left untouched" >&2; exit 1; fi; done; mktemp -d .tako.XXXXXXXX'"#)
        .output().map_err(error)?;
    let tmp = std::str::from_utf8(&remote.stdout).map_err(error)?.trim();
    if !remote.status.success()
        || tmp.len() != 14
        || !tmp.starts_with(".tako.")
        || !tmp[6..].bytes().all(|c| c.is_ascii_alphanumeric())
    {
        return Err("cannot create remote staging directory".into());
    }
    let result = (|| {
        for (name, bytes) in [("tako-session", session), ("tako", program)] {
            let command =
                format!("sh -c 'umask 077; cd \"$HOME/.local/bin/{tmp}\" && cat > {name}'");
            let mut child = ssh(host)?
                .arg(command)
                .stdin(Stdio::piped())
                .spawn()
                .map_err(error)?;
            let sent = child.stdin.take().unwrap().write_all(&bytes);
            let status = child.wait().map_err(error)?;
            sent.map_err(error)?;
            if !status.success() {
                return Err(format!("upload failed; staging directory {tmp}"));
            }
        }
        let command = format!(
            r#"sh -c 'set -eu
cd "$HOME/.local/bin/{tmp}"
check() {{ if command -v sha256sum >/dev/null; then sha256sum "$1"; else shasum -a 256 "$1"; fi; }}
test "$(check tako)" = "{cli_hash}  tako"
test "$(check tako-session)" = "{digest}  tako-session"
chmod 700 tako tako-session
./tako server --help >/dev/null
if test -e ../tako || test -L ../tako || test -e ../tako-session || test -L ../tako-session; then
  echo "Existing commands left untouched" >&2
  exit 1
fi
ln tako-session ../tako-session
ln tako ../tako
rm tako tako-session
cd ..
rmdir {tmp}'"#
        );
        if !ssh(host)?.arg(command).status().map_err(error)?.success() {
            return Err(format!("installation failed; inspect ~/.local/bin/{tmp}"));
        }
        Ok(json!({"host":host,"target":target,"sha256":cli_hash,"runtime":digest}))
    })();
    if result.is_err() {
        let _=ssh(host)?.arg(format!(r#"sh -c 'cd "$HOME/.local/bin/{tmp}" || exit; rm -f tako tako-session; cd ..; rmdir {tmp}'"#)).status();
    }
    result
}

#[test]
fn probe_distinguishes_missing_tools_from_bad_connections() {
    for (system, target) in [
        ("Linux x86_64", "linux-x86_64"),
        ("Linux aarch64", "linux-arm64"),
        ("Linux arm64", "linux-arm64"),
        ("Darwin arm64", "macos-arm64"),
    ] {
        let missing = parse_probe(&format!("{system}\nmissing\n")).unwrap();
        assert_eq!(missing["target"], target);
        assert_eq!(missing["installed"], false);
        let ready = parse_probe(&format!("{system}\nready\n")).unwrap();
        assert_eq!(ready["installed"], true);
        assert!(ready["version"].is_null());
        assert_eq!(ready["availableVersion"], missing["version"]);
    }
    for invalid in [
        "",
        "Linux x86_64\nconflict",
        "Linux x86_64\nmissing\nbanner",
        "Darwin x86_64\nmissing",
    ] {
        assert!(parse_probe(invalid).is_err());
    }
}
