# Tako — package the server and host tools from one TakoCore release
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
"""Verify every release archive and copy only the expected host binaries."""

import hashlib
import json
import os
import plistlib
from pathlib import Path
import subprocess
import tarfile
import tempfile
import zipfile

ROOT = Path(__file__).resolve().parents[1]
PIN = ROOT / "packaging/remote-tools.json"
URL = "https://github.com/alex09x/tako-core/releases/download"


def verified(data, digest, name):
    if hashlib.sha256(data).hexdigest() != digest:
        raise ValueError(f"Unexpected SHA-256 for {name}")
    return data


def fetch(version, asset):
    cache = ROOT / "target" / "remote-packages" / version
    cache.mkdir(parents=True, exist_ok=True)
    path = cache / asset["archive"]
    if not path.exists():
        with tempfile.TemporaryDirectory(dir=cache) as tmp:
            dest = Path(tmp) / "download"
            subprocess.run(["curl", "--fail", "--silent", "--show-error", "--location",
                            "--proto", "=https", "--retry", "3", "--max-time", "120",
                            "--output", str(dest), f"{URL}/v{version}/{path.name}"], check=True)
            verified(dest.read_bytes(), asset["sha256"], path.name)
            os.replace(dest, path)
    verified(path.read_bytes(), asset["sha256"], path.name)
    return path


def unpack(path, version, platform, asset):
    prefix = f"tako-remote-{version}-{platform}/"
    tools = {}
    with (zipfile.ZipFile(path) if path.suffix == ".zip" else tarfile.open(path)) as archive:
        for name in ("tako", "tako-session"):
            member = prefix + name
            if isinstance(archive, zipfile.ZipFile):
                data = archive.read(member)
            else:
                if not archive.getmember(member).isfile():
                    raise ValueError(f"Expected regular file: {member}")
                with archive.extractfile(member) as stream:
                    data = stream.read()
            tools[name] = verified(data, asset[name], member)
    return tools


def menu_app(app, target, run, version, number):
    contents = Path(app) / "Contents/Library/LoginItems/Tako Server.app/Contents"
    exe = contents / "MacOS/Tako Server"
    exe.parent.mkdir(parents=True, exist_ok=True)
    bundle_id = os.environ.get("TAKO_BUNDLE_ID", "com.tako-core.terminal")
    resources = contents / "Resources"
    resources.mkdir(exist_ok=True)
    (resources / "AppIcon.icns").write_bytes((Path(app) / "Contents/Resources/AppIcon.icns").read_bytes())
    info = {"CFBundleName": "Tako Server", "CFBundleExecutable": exe.name,
            "CFBundleIconFile": "AppIcon.icns",
            "CFBundleIdentifier": bundle_id + ".server-menu", "CFBundlePackageType": "APPL",
            "CFBundleVersion": number, "CFBundleShortVersionString": version,
            "LSMinimumSystemVersion": "14.0", "LSUIElement": True}
    (contents / "Info.plist").write_bytes(plistlib.dumps(info))
    shared = "swift/Sources/TakoApp/Features/Sessions"
    run(["swiftc", *target, "-O", "swift/ServerMenu/main.swift", f"{shared}/SessionShell.swift",
         f"{shared}/SessionDisplay.swift", "-o", str(exe)],
        "build Tako Server menu bar app")


def bundle(app, version):
    pin = json.loads(PIN.read_text())
    if pin["version"] != version:
        raise ValueError("Tako Remote tools must match the Swift SDK release")
    contents = Path(app) / "Contents"
    for platform, asset in pin["platforms"].items():
        tools = unpack(fetch(version, asset), version, platform, asset)
        dest = contents / "Resources" / "Remote" / platform
        dest.mkdir(parents=True, exist_ok=True)
        for name, data in tools.items():
            path = dest / name
            path.write_bytes(data)
            path.chmod(0o644)
        if platform == "macos-arm64":
            server = contents / "Helpers" / "tako-server"
            server.parent.mkdir(exist_ok=True)
            preview = os.environ.get("TAKO_PREVIEW_SERVER")
            if preview and os.environ.get("TAKO_CODESIGN_IDENTITY") != "-":
                raise ValueError("Development server requires an ad-hoc preview build")
            server.write_bytes(Path(preview).read_bytes() if preview else tools["tako"])
            server.chmod(0o755)
