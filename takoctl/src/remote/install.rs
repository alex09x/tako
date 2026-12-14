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

pub fn install(host: &str, files: &[&str]) -> Result<Value> {
    let output = ssh(host)?.arg("uname -sm").output().map_err(error)?;
    if !output.status.success() {
        return Err("SSH platform probe failed".into());
    }
    let target = match output.stdout.trim_ascii() {
        b"Linux x86_64" => "linux-x86_64",
        b"Linux aarch64" | b"Linux arm64" => "linux-arm64",
        b"Darwin arm64" => "macos-arm64",
        _ => return Err("expected Linux x86_64, Linux arm64 or macOS arm64".into()),
    };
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
