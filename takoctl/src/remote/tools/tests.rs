/*
 * tako — Terminal emulator
 * Copyright (c) 2026 Alexander Panasenko
 *
 * Contact: alex@prod.codes
 * Author: https://prod.codes/about/
 * Project: https://github.com/alex09x/tako
 * SPDX-License-Identifier: MIT
 */

//! The host is a directory of this computer, and its tools are scripts.

mod probe;
mod server;
mod update;

use super::*;
use serde_json::json;
use std::fs::{self, File};
use std::os::unix::fs::{MetadataExt, PermissionsExt, symlink};
use std::path::PathBuf;
use std::process::{ChildStdin, ExitStatus};
use std::thread::JoinHandle;
use tako_client::FEATURES;

/// What a server of Tako 0.3 says it can do.
const OLDER: [&str; 3] = ["session.run", "layout.v1", "session.closeAll"];

/// A server tool that notes in `log` how it was called. `version` is all it
/// answers to `--version`, and `help` what it does when it is tried.
fn tool(version: &str, help: &str) -> String {
    let version = match version {
        "" => "echo usage >&2; exit 1".to_owned(),
        _ => format!("echo tako {version}"),
    };
    format!(
        r#"#!/bin/sh
cd "$HOME"
case "$*" in "server serve") read -r _; exit ;; esac
echo "$*" >> log
case "$*" in
--version) {version} ;;
"server --help") {help} ;;
"--json server status")
  now=$(cat status); echo "$now"
  case "$now" in *pid*) ;; *) exit 1 ;; esac ;;
"server stop --pid "*)
  if grep -q "\"pid\":$4[,}}]" status; then
    tells '{{}}'; (sleep 0.2; kill "$4") >/dev/null 2>&1 &
  else
    echo tako: another server runs >&2; exit 1
  fi ;;
"server start")
  if kill -0 "$(cat pid)" 2>/dev/null; then echo too early >> log; fi
  grep -q pid status || begins .local/bin/tako ;;
esac
"#
    )
}

/// A session runtime that `version` tells from others. As the real one it makes
/// a directory whenever it is called. `tried` is what it does then.
fn runtime(version: &str, tried: &str) -> String {
    format!("#!/bin/sh\nmkdir -p \"${{ZMX_DIR:?}}/logs\" # {version}\n{tried}\n")
}

struct Stand {
    home: PathBuf,
    /// The tools that this Tako brings.
    new: [String; 2],
    /// It ends with its input at the latest.
    server: Option<(JoinHandle<ExitStatus>, ChildStdin)>,
    /// The input of the servers that start later.
    _life: File,
}

impl Stand {
    fn new(name: &str) -> Self {
        let home = std::env::temp_dir().join(format!("takoctl-{name}-{}", std::process::id()));
        let _ = fs::remove_dir_all(&home);
        fs::create_dir_all(home.join("programs")).unwrap();
        let life = home.join("life");
        let made = Command::new("mkfifo").arg(&life).status().unwrap();
        assert!(made.success());
        let life = File::options().read(true).write(true).open(life).unwrap();
        let stand = Self {
            home,
            new: [runtime("new", ":"), tool("0.4.0", ":")],
            server: None,
            _life: life,
        };
        let none = json!({"ok":false,"error":{"message":"broker not running"}});
        stand.write("status", &format!("{none}\n"));
        // What the server says from now on, whole at any moment.
        let tells =
            "#!/bin/sh\necho \"$1\" > \"$HOME/says\"; /bin/mv \"$HOME/says\" \"$HOME/status\"\n";
        stand.write("programs/tells", tells);
        // Starts PROGRAM as a server that has FEATURES, all if there are none,
        // unless the test says what is there then.
        stand.write(
            "programs/begins",
            r#"#!/bin/sh
cd "$HOME"
if test -f started; then tells "$(cat started)"; exit; fi
/bin/sh "$HOME/$1" server serve < life > /dev/null 2>&1 &
echo $! > "last ${1##*/}"
tells "{\"ok\":true,\"result\":{\"pid\":$!,\"features\":[${2-$(cat able)}]}}"
"#,
        );
        let able = FEATURES.map(|feature| format!("\"{feature}\"")).join(",");
        stand.write("able", &able);
        // The first server is from before the update, whatever its file is.
        stand.tells(
            r#"case "$1" in
"/proc/$(cat "$HOME/last tako" 2>/dev/null)/exe") cd "$HOME/.local/bin"; echo "$(pwd -P)/tako" ;;
*) echo /bin/sh ;;
esac"#,
            "exit 1",
        );
        stand
    }

    /// One with the tools of an older Tako, which do not tell their version.
    fn older(name: &str) -> Self {
        let stand = Self::new(name);
        stand.has(&runtime("old", ":"), &tool("", ":"));
        stand
    }

    fn write(&self, path: &str, text: &str) {
        fs::write(self.home.join(path), text).unwrap();
        fs::set_permissions(self.home.join(path), PermissionsExt::from_mode(0o755)).unwrap();
    }

    fn has(&self, runtime: &str, server: &str) {
        fs::create_dir_all(self.home.join(".local/bin")).unwrap();
        self.write(".local/bin/tako-session", runtime);
        self.write(".local/bin/tako", server);
    }

    fn tools(&self) -> [String; 2] {
        package::NAMES.map(|name| {
            fs::read_to_string(self.home.join(".local/bin").join(name)).unwrap_or_default()
        })
    }

    /// Everything beside the tools.
    fn leftovers(&self) -> Vec<String> {
        let names = fs::read_dir(self.home.join(".local/bin")).unwrap();
        names
            .map(|entry| entry.unwrap().file_name().into_string().unwrap())
            .filter(|name| !package::NAMES.contains(&name.as_str()))
            .collect()
    }

    fn log(&self) -> Vec<String> {
        let log = fs::read_to_string(self.home.join("log")).unwrap_or_default();
        log.lines().map(str::to_owned).collect()
    }

    /// A server that runs as `program` and lists `features`.
    fn runs(&mut self, program: &str, features: &[&str]) {
        let program = self.home.join(program);
        let mut child = Command::new("/bin/sh")
            .arg(program)
            .args(["server", "serve"])
            .env("HOME", &self.home)
            .stdin(Stdio::piped())
            .spawn()
            .unwrap();
        let status = json!({"ok":true,"result":{"pid":child.id(),"features":features}});
        self.write("status", &format!("{status}\n"));
        self.write("pid", &child.id().to_string());
        let stdin = child.stdin.take().unwrap();
        self.server = Some((std::thread::spawn(move || child.wait().unwrap()), stdin));
    }

    /// The system tells what `file` prints as the file of a process, or what
    /// `inode` prints as its number on a Mac.
    fn tells(&self, file: &str, inode: &str) {
        self.write("programs/readlink", &format!("#!/bin/sh\n{file}\n"));
        self.write("programs/lsof", &format!("#!/bin/sh\n{inode}\n"));
    }

    fn still_runs(&self) -> bool {
        !self.server.as_ref().unwrap().0.is_finished()
    }

    fn act(&self, action: &str) -> Result<Value> {
        self.ask(action, action != "probe")
    }

    fn ask(&self, action: &str, with_files: bool) -> Result<Value> {
        self.with(&self.new, "0.4.0", action, with_files)
    }

    /// The same for a Tako that brings `new` tools of its own `version`.
    fn with(
        &self,
        new: &[String; 2],
        version: &str,
        action: &str,
        with_files: bool,
    ) -> Result<Value> {
        let sums = new.clone().map(|tool| {
            use sha2::{Digest, Sha256};
            format!("{:x}", Sha256::digest(tool))
        });
        let tools = json!({"tako-session":sums[0],"tako":sums[1]});
        let platforms = json!({"linux-x86_64":tools,"linux-arm64":tools,"macos-arm64":tools});
        let names = ["tako", "tako-session"].map(|name| format!("new-{version}-{name}"));
        self.write(&names[1], &new[0]);
        self.write(&names[0], &new[1]);
        let files = names.map(|name| self.home.join(name));
        let files = files.each_ref().map(|path| path.to_str().unwrap());
        let programs = self.home.join("programs");
        let ssh = || {
            let mut shell = Command::new("/bin/sh");
            shell.env("HOME", &self.home).arg("-c");
            shell.env(
                "PATH",
                format!("{}:/usr/bin:/bin:/usr/sbin:/sbin", programs.display()),
            );
            Ok(shell)
        };
        let pin = json!({"version":version,"platforms":platforms});
        let files = if with_files { &files[..] } else { &[] };
        Host { ssh: &ssh, pin }.run(action, files)
    }

    /// Nothing has changed there, and nothing was left behind.
    fn refuses(&self, action: &str, reason: &str) {
        let before = self.tools();
        assert_eq!(self.act(action).unwrap_err(), reason);
        assert_eq!(self.tools(), before);
        assert_eq!(self.leftovers(), [""; 0]);
    }
}

impl Drop for Stand {
    fn drop(&mut self) {
        let _ = fs::remove_dir_all(&self.home);
    }
}
