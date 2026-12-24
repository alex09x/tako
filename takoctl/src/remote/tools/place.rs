/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! Puts the tools into `~/.local/bin` of a host. Nothing there changes before
//! the new files have arrived complete and run.

use super::Host;
use super::package::{NAMES, Package, SUM};
use tako_client::wire::Result;

/// Two new names for files that nobody has made in the meantime. If the
/// connection breaks between the two, the script goes on all the same.
const INSTALL: &str = r#"
for name in tako-session tako; do
  if test -e "../$name" || test -L "../$name"; then
    echo "There is a ~/.local/bin/$name already. It was left untouched." >&2
    exit 1
  fi
done
trap "" HUP INT TERM
ln tako-session ../tako-session
ln tako ../tako || { rm ../tako-session; exit 1; }"#;

/// Replaces the tools with the hashes `$found`. Programs that run keep the old
/// files. Only one update at a time looks at the tools and changes them, as
/// each of two could leave one of its files there.
const UPDATE: &str = r#"
lock=../.tako.lock
n=0
until mkdir $lock 2>/dev/null; do
  if test $n -ge 100; then
    echo "Another update is at work there. If none is, remove ~/.local/bin/.tako.lock." >&2
    exit 1
  fi
  sleep 0.1
  n=$((n + 1))
done
trap "rm -f old; rmdir $lock" EXIT
trap "exit 1" HUP INT TERM
for name in tako-session tako; do
  if test -L "../$name"; then
    echo "~/.local/bin/$name is a link. Update what it points to." >&2
    exit 1
  fi
done
if test "$(sum ../tako-session) $(sum ../tako)" != "$found"; then
  echo "Somebody else has changed the tools there. Try again." >&2
  exit 1
fi
cp -p ../tako-session old
trap "" HUP INT TERM
mv -f tako-session ../tako-session
mv -f tako ../tako || {
  mv -f old ../tako-session || {
    trap "rmdir $lock" EXIT
    echo "Only a part is updated. The old tako-session is in $PWD/old." >&2
  }
  exit 1
}"#;

pub(super) fn install(host: &Host, package: &Package) -> Result<()> {
    Staging::new(host)?.place(package, INSTALL)
}

/// `found` are the hashes of the tools that the update is for.
pub(super) fn update(host: &Host, package: &Package, found: &[String; 2]) -> Result<()> {
    let script = format!("found=\"{}\"{UPDATE}", found.join(" "));
    Staging::new(host)?.place(package, &script)
}

/// A private directory beside the tools. It goes with this value, unless it has
/// the only copy of something.
struct Staging<'a> {
    host: &'a Host<'a>,
    name: String,
}

impl<'a> Staging<'a> {
    fn new(host: &'a Host<'a>) -> Result<Self> {
        let made = host.sh(r#"set -eu
umask 077
mkdir -p "$HOME/.local/bin"
cd "$HOME/.local/bin"
mktemp -d .tako.XXXXXXXX"#)?;
        // It becomes a part of scripts.
        let name = made.trim_end();
        let random = name.strip_prefix(".tako.").unwrap_or("");
        if random.len() != 8 || !random.bytes().all(|c| c.is_ascii_alphanumeric()) {
            return Err("Unexpected SSH response. Check remote shell startup output.".into());
        }
        let name = name.to_owned();
        Ok(Self { host, name })
    }

    /// Runs `script` in the directory when both tools are there and run. The
    /// runtime makes a directory for its sessions whatever it is asked.
    fn place(&self, package: &Package, script: &str) -> Result<()> {
        let dir = format!(r#""$HOME/.local/bin/{}""#, self.name);
        let mut whole = String::from("true");
        for (name, (data, sum)) in NAMES.iter().zip(&package.tools) {
            self.host.feed(&format!("cat > {dir}/{name}"), data)?;
            whole += &format!(r#" && test "$(sum {name})" = {sum}"#);
        }
        self.host.sh(&format!(
            r#"{SUM}
set -eu
cd {dir}
{{ {whole}; }} || {{ echo "The upload is incomplete." >&2; exit 1; }}
chmod 700 tako tako-session
./tako server --help >/dev/null
ZMX_DIR=$PWD/try ./tako-session --version >/dev/null
{script}"#
        ))?;
        Ok(())
    }
}

impl Drop for Staging<'_> {
    fn drop(&mut self) {
        let name = &self.name;
        let _ = self.host.sh(&format!(
            r#"cd "$HOME/.local/bin/{name}" && rm -rf tako tako-session try && cd .. && rmdir {name}"#
        ));
    }
}
