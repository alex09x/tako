#!/usr/bin/env python3
# tako — macOS application packaging
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
"""Build the macOS app: upstream's Swift app layer over the tako-core engine.

Produces Tako.app. The engine's static library and TakoCoreUI (from the
pinned tako-core release), the Objective-C helpers and all of upstream's
Swift link into one binary -- nothing loads at runtime that isn't in the
bundle.
"""
import hashlib, json, os, subprocess, sys, shutil, plistlib
import tako_core
import remote_tools
from macapp_signing import sign_bundle
from macapp_privacy import PRIVACY_USAGE_DESCRIPTIONS

ROOT = os.path.dirname(os.path.dirname(os.path.abspath(__file__)))
os.chdir(ROOT)
# Overridable for a test-only copy (scripts/e2e-persist.sh): its own path and
# bundle id, so its saved windows and Application Support are its own.
BUILD = os.environ.get("TAKO_APP_DIR", "target/macapp")
APP = os.path.join(BUILD, "Tako.app")
# Shown in the About window. The full licence, with every copyright
# notice it requires, ships in the bundle as Contents/Resources/LICENSE.
COPYRIGHT = "Tako. MIT licensed."


def git(*args, default=""):
    """A git query whose failure is not fatal -- a source tarball has no .git."""
    r = subprocess.run(["git", *args], capture_output=True, text=True)
    return r.stdout.strip() if r.returncode == 0 else default


# The version a user sees, and the build number Apple orders updates by.
#
# Both are derived rather than typed, so a release cannot ship claiming a
# version nobody bumped. TAKO_VERSION overrides the marketing string for a
# tagged build; otherwise the nearest tag names it, and an untagged tree is
# honestly 0.0.0. The build number is the commit count, which only ever
# increases -- Apple rejects an update whose CFBundleVersion did not.
VERSION = os.environ.get("TAKO_VERSION") or (
    git("describe", "--tags", "--abbrev=0", default="").lstrip("v") or "0.0.0")
BUILD_NUMBER = os.environ.get("TAKO_BUILD_NUMBER") or git(
    "rev-list", "--count", "HEAD", default="1")

def run(cmd, what):
    r = subprocess.run(cmd, capture_output=True, text=True)
    if r.returncode != 0:
        print(r.stdout)
        print(r.stderr)
        sys.exit(f"failed: {what}")
    return r

def swift_files(root):
    out = []
    for d, _, fs in os.walk(root):
        out += [os.path.join(d, f) for f in sorted(fs) if f.endswith(".swift")]
    return out

sdk = subprocess.run(["xcrun", "--sdk", "macosx", "--show-sdk-path"],
                     capture_output=True, text=True).stdout.strip()
# macOS 14: TakoTerminalNSView drives its redraws from CADisplayLink,
# which does not exist before 14. The app cannot both ship that surface
# and claim to run on 13.
MACOS_DEPLOYMENT_TARGET = "14.0"
BASE = ["-target", f"arm64-apple-macos{MACOS_DEPLOYMENT_TARGET}", "-sdk", sdk]
# Enforce this minimum even if the caller exports a newer target: Rust build
# scripts and their C dependencies must match the Swift target and Info.plist.
os.environ["MACOSX_DEPLOYMENT_TARGET"] = MACOS_DEPLOYMENT_TARGET
# Xcode puts the toolchain's clang directly on PATH. Give C build scripts
# the same native SDK as Swift instead of relying on the xcrun driver shim.
os.environ["SDKROOT"] = sdk
# Release builds optimise; local ones stay incremental, which is the
# difference between a minute and a few seconds.
RELEASE = os.environ.get("RELEASE") == "1"
OPT = ["-O", "-whole-module-optimization"] if RELEASE else [
    "-Onone", "-incremental", "-enable-batch-mode",
    "-output-file-map", os.path.join(BUILD, "output-file-map.json"),
    "-module-cache-path", os.path.join(BUILD, "modulecache"),
]


def stamp(paths):
    """Newest mtime across paths, for skipping unchanged build steps."""
    newest = 0.0
    for p in paths:
        if os.path.isfile(p):
            newest = max(newest, os.path.getmtime(p))
        else:
            for d, _, fs in os.walk(p):
                for f in fs:
                    newest = max(newest, os.path.getmtime(os.path.join(d, f)))
    return newest


def up_to_date(output, inputs):
    """True when `output` is newer than everything in `inputs`."""
    if RELEASE or not os.path.exists(output):
        return False
    return os.path.getmtime(output) >= stamp(inputs)

os.makedirs(BUILD, exist_ok=True)

# The engine and its terminal views: the tako-core release swift/Package.swift
# pins, as Package.resolved records it (scripts/tako_core.py). Its framework
# brings the engine's static library and C headers for this platform.
try:
    tako_core.resolve()
    CORE = tako_core.locate()
except tako_core.Unresolved as e:
    sys.exit(f"failed: tako-core: {e}")
CORE_SLICE = CORE["slices"]["macos-arm64"]
# What a product of the release depends on beyond the files themselves: the
# release, the build mode and the compiler (a .swiftmodule from another
# Swift cannot be imported).
SWIFT_VERSION = run(["swiftc", "--version"], "swiftc version").stdout.strip().splitlines()[0]
CORE_KEY = f"{CORE['revision']} {'release' if RELEASE else 'debug'} {SWIFT_VERSION}"


def keyed(stamp_path, outputs, inputs):
    """Whether every output exists, is newer than its inputs and was built
    for CORE_KEY (recorded in `stamp_path`)."""
    try:
        with open(stamp_path) as f:
            same = f.read() == CORE_KEY
    except OSError:
        return False
    return same and all(up_to_date(o, inputs) for o in outputs)


def forget_key(stamp_path):
    """Before a rebuild: outputs left half-written by a failed rebuild must
    not pass for the key the stamp named before."""
    try:
        os.remove(stamp_path)
    except FileNotFoundError:
        pass


def record_key(stamp_path):
    with open(stamp_path, "w") as f:
        f.write(CORE_KEY)

# This app is linked with `swiftc` directly, so compile the Metal resource
# explicitly rather than relying on SwiftPM's automatic resource handling.
# The result is named default.metallib and shipped in Resources, because that
# is the one library `MTLDevice.makeDefaultLibrary(bundle:)` -- what
# MetalTerminalRenderer asks for -- will load.
metal_src = CORE["shader"]
metallib_stamp = os.path.join(BUILD, "default.metallib.key")
if not keyed(metallib_stamp, [os.path.join(BUILD, "default.metallib")], [metal_src, __file__]):
    forget_key(metallib_stamp)
    air = os.path.join(BUILD, "TerminalShaders.air")
    # Match the app's macOS 14 deployment target. A newer build SDK defaults
    # to its own Metal language version (Xcode 26 emits Metal 4.0), which
    # macOS 15 cannot load and silently sends every surface to CPU rendering.
    run(["xcrun", "-sdk", "macosx", "metal", "-std=metal3.1",
         "-mmacosx-version-min=14.0", "-c", metal_src, "-o", air], "compile metal shader")
    run(["xcrun", "-sdk", "macosx", "metallib", air, "-o", os.path.join(BUILD, "default.metallib")], "link metallib")
    record_key(metallib_stamp)

# Upstream imports this as a module, so it is built first.
for name, root in [("TakoKit", "swift/Sources/TakoKit")]:
    run(["swiftc", "-emit-module", "-emit-library", "-static",
         "-module-name", name,
         "-emit-module-path", os.path.join(BUILD, name + ".swiftmodule"),
         "-o", os.path.join(BUILD, "lib" + name + ".a"),
         *BASE, *swift_files(root)], f"module {name}")

if not up_to_date(os.path.join(BUILD, "TakoObjC.o"), ["swift/Sources/TakoObjC"]):
  run(["clang", "-c", "-fobjc-arc", *BASE[:2], "-isysroot", sdk,
     "-o", os.path.join(BUILD, "TakoObjC.o"),
     "swift/Sources/TakoObjC/TakoObjC.m"], "objc helpers")

# TakoCoreUI, a module of its own as the package defines it, compiled from
# the release's sources against the release's engine headers. Rebuilt when
# the release, the build mode, the compiler or this script changes.
CORE_HEADERS = ["-Xcc", "-I" + CORE_SLICE["headers"], "-I", CORE_SLICE["headers"]]
core_ui_lib = os.path.join(BUILD, "libTakoCoreUI.a")
core_ui_module = os.path.join(BUILD, "TakoCoreUI.swiftmodule")
core_ui_stamp = os.path.join(BUILD, "TakoCoreUI.key")
if not keyed(core_ui_stamp, [core_ui_lib, core_ui_module], [__file__]):
    forget_key(core_ui_stamp)
    run(["swiftc", "-emit-module", "-emit-library", "-static", "-parse-as-library",
         "-module-name", "TakoCoreUI", *BASE,
         *(["-O", "-whole-module-optimization"] if RELEASE else ["-Onone"]),
         *CORE_HEADERS,
         "-emit-module-path", core_ui_module,
         "-o", core_ui_lib, *tako_core.ui_swift_files(CORE)], "module TakoCoreUI")
    record_key(core_ui_stamp)

remote = os.path.join(CORE["checkout"], "remote")
remote_lib = os.path.join(BUILD, "libTakoRemote.a")
remote_module = os.path.join(BUILD, "TakoRemote.swiftmodule")
remote_sources = swift_files(os.path.join(remote, "Sources", "TakoRemote"))
if not remote_sources:
    sys.exit("Missing TakoRemote in the pinned SDK. Resolve swift/Package.swift again.")
run(["swiftc", "-emit-module", "-emit-library", "-static", "-parse-as-library",
     "-module-name", "TakoRemote", *BASE, "-emit-module-path", remote_module,
     "-o", remote_lib, *remote_sources], "module TakoRemote")

files = swift_files("swift/Sources/TakoApp")

# The incremental build needs an object file named for every source. It is
# regenerated each run, because a stale map sends new files to a temporary
# directory the linker then cannot find.
if not RELEASE:
    import json
    os.makedirs(os.path.join(BUILD, "obj"), exist_ok=True)
    file_map = {"": {"swift-dependencies": f"{BUILD}/obj/master.swiftdeps"}}
    seen = {}
    for f in files:
        base = os.path.splitext(os.path.basename(f))[0]
        n = seen.get(base, 0)
        seen[base] = n + 1
        key = base if n == 0 else f"{base}-{n}"
        file_map[f] = {"object": f"{BUILD}/obj/{key}.o",
                       "swift-dependencies": f"{BUILD}/obj/{key}.swiftdeps"}
    with open(os.path.join(BUILD, "output-file-map.json"), "w") as fh:
        json.dump(file_map, fh, indent=1)

binary = os.path.join(BUILD, "Tako")
run(["swiftc", "-module-name", "Tako", *BASE, *OPT,
     "-import-objc-header", "swift/Sources/TakoApp/_TakoShim/Tako-Bridging-Header.h",
     *CORE_HEADERS,
     "-Xcc", "-I" + os.path.abspath("swift/Sources/TakoObjC"),
     "-I", BUILD,
     "-o", binary,
     *files,
     os.path.join(BUILD, "TakoObjC.o"),
     os.path.join(BUILD, "libTakoKit.a"),
     core_ui_lib, remote_lib,
     CORE_SLICE["library"],
     "-framework", "Cocoa", "-framework", "SwiftUI",
     "-framework", "UserNotifications", "-framework", "CoreText",
     "-framework", "UniformTypeIdentifiers", "-framework", "Carbon",
     "-framework", "ServiceManagement",
     ], "link app")

# Bundle it, because LaunchServices -- and therefore tabs, the dock icon and
# window restoration -- only work for a real .app.
if os.path.exists(APP):
    shutil.rmtree(APP)
macos = os.path.join(APP, "Contents", "MacOS")
res = os.path.join(APP, "Contents", "Resources")
os.makedirs(macos); os.makedirs(res)
shutil.copy(binary, os.path.join(macos, "Tako"))
# takoctl, the command-line side of remote control: next to the app, where
# the shell integration's `path` feature puts it on every pane's PATH.
run(["mitts", "build", "--release", "--manifest-path", "takoctl/Cargo.toml"], "build takoctl")
shutil.copy("takoctl/target/release/takoctl", os.path.join(macos, "takoctl"))
remote_tools.bundle(APP, CORE["version"])
# Scripts belong in sealed Resources rather than the signed Mach-O directory.
shutil.copy("scripts/tako-hook.py", os.path.join(res, "tako-hook.py"))
panels = os.path.join(res, "PanelPlugins")
plugin_excludes = shutil.ignore_patterns("tests", ".*")
shutil.copytree("plugins", panels, ignore=plugin_excludes)
shutil.copytree("examples/git-review", os.path.join(panels, "git-review"), ignore=plugin_excludes)
# Upstream's interface files: the menu bar, the window styles, and the
# scripting definition. Their Swift loads these by name, so they ship
# compiled into Resources exactly as its Xcode target does.
for d, _, fs in os.walk("swift/Sources/TakoApp"):
    for f in fs:
        if f.endswith(".xib"):
            run(["ibtool", "--compile",
                 os.path.join(res, f[:-4] + ".nib"), os.path.join(d, f)],
                f"compile {f}")
# MIT requires the copyright notices to travel with every copy.
shutil.copy("LICENSE", os.path.join(res, "LICENSE"))
shutil.copy(os.path.join(BUILD, "default.metallib"), os.path.join(res, "default.metallib"))
# The brand mark, rendered by brand/make-icons.swift.
shutil.copy("brand/out/TakoCore.icns", os.path.join(res, "AppIcon.icns"))
remote_tools.menu_app(APP, BASE, run, VERSION, BUILD_NUMBER)
shutil.copytree("swift/Resources/themes", os.path.join(res, "themes"))
# Upstream bundles its default font rather than relying on what happens to
# be installed. macOS registers everything under ATSApplicationFontsPath.
shutil.copytree("swift/Resources/fonts", os.path.join(res, "fonts"))
# Upstream's shell integration. Without it the shell never reports its
# directory or its prompt boundaries, so window titles stay empty and
# prompt jumping does nothing.
shutil.copytree("swift/Resources/shell-integration",
                os.path.join(res, "tako", "shell-integration"))
run(["xcrun", "actool", "swift/Resources/Assets.xcassets",
     "--compile", res, "--platform", "macosx",
     "--minimum-deployment-target", "14.0",
     "--app-icon", "AppIcon",
     "--output-partial-info-plist", os.path.join(BUILD, "assets.plist")],
    "compile assets")

with open(os.path.join(APP, "Contents", "Info.plist"), "wb") as f:
    plistlib.dump({
        **PRIVACY_USAGE_DESCRIPTIONS,
        "CFBundleName": "Tako",
        "CFBundleDisplayName": "Tako",
        "CFBundleIdentifier": os.environ.get("TAKO_BUNDLE_ID", "com.tako-core.terminal"),
        "CFBundleExecutable": "Tako",
        "CFBundlePackageType": "APPL",
        "CFBundleShortVersionString": VERSION,
        "CFBundleVersion": BUILD_NUMBER,
        "TakoSourceCommit": git("rev-parse", "HEAD"),
        "LSMinimumSystemVersion": MACOS_DEPLOYMENT_TARGET,
        "NSHighResolutionCapable": True,
        "NSPrincipalClass": "NSApplication",
        # NSApplicationMain finds the app delegate through this nib.
        "NSMainNibFile": "MainMenu",
        "ATSApplicationFontsPath": "fonts",
        "CFBundleIconFile": "AppIcon.icns",
        "NSHumanReadableCopyright": COPYRIGHT,
    }, f)


# Signing.
#
# Two identities, and which one you get is a property of the machine rather
# than a flag: a build here signs ad-hoc, and a build on a machine holding a
# Developer ID Application certificate signs with it and turns on the
# hardened runtime, which notarization requires. Set TAKO_CODESIGN_IDENTITY
# to name one explicitly, or to "-" to force an ad-hoc build even where a
# real certificate exists.
#
# The main app allows user-requested media and Apple Events capabilities.
# macOS consent remains separate; signing does not grant privacy access.
# Helpers retain their own minimal signatures, without those capabilities.
def codesign_identity():
    forced = os.environ.get("TAKO_CODESIGN_IDENTITY")
    if forced:
        return forced
    r = subprocess.run(["security", "find-identity", "-v", "-p", "codesigning"],
                       capture_output=True, text=True)
    # Prefer Developer ID Application for distribution
    for line in r.stdout.splitlines():
        if "Developer ID Application" in line and "afonya" not in line and "student.su" not in line:
            return line.split('"')[1]
    # Prefer Alexander Panasenko (alex@prod.codes)
    for line in r.stdout.splitlines():
        if "Alexander Panasenko (alex@prod.codes)" in line:
            return line.split('"')[1]
    # Fall back to Apple Development certificate if present
    for line in r.stdout.splitlines():
        if "Apple Development" in line and "afonya" not in line and "student.su" not in line:
            return line.split('"')[1]
    # Fall back to any other valid codesigning certificate
    for line in r.stdout.splitlines():
        if ")" in line and '"' in line:
            name = line.split('"')[1]
            if name and "afonya" not in name and "student.su" not in name:
                return name
    return "-"



identity = codesign_identity()
adhoc = identity == "-"

# The session runtime (session-persistence): tako-session as tako-core
# released it, checked against the hash pinned in packaging/session-runtime.json
# (scripts/session_runtime.py). TAKO_WITH_ZMX=0 leaves it out. The runtime
# is signed on its own first, and the
# manifest records the hash of that signed file -- what Tako checks before it
# runs one. The app's signature then seals it without re-signing it.
if os.environ.get("TAKO_WITH_ZMX") != "0":
    built = run([sys.executable, "scripts/session_runtime.py"],
                "fetch the session runtime").stdout.strip().splitlines()[-1]
    helpers = os.path.join(APP, "Contents", "Helpers")
    os.makedirs(helpers, exist_ok=True)
    helper = os.path.join(helpers, "tako-session")
    shutil.copy2(built, helper)
    with open(os.path.join(os.path.dirname(built), "source.json")) as f:
        source = json.load(f)
    with open(helper, "rb") as f:
        digest = hashlib.sha256(f.read()).hexdigest()
    with open(os.path.join(APP, "Contents", "Resources", "session-runtime.json"), "w") as f:
        json.dump({**source, "path": "Contents/Helpers/tako-session", "sha256": digest}, f, indent=2, sort_keys=True)
    # The runtime's own notices ship with it.
    licenses = os.path.join(APP, "Contents", "Resources", "Licenses")
    os.makedirs(licenses, exist_ok=True)
    for notice in ("LICENSE-tako-session", "LICENSE-zmx", "NOTICE-tako-session"):
        shutil.copy2(os.path.join(os.path.dirname(built), notice), os.path.join(licenses, notice))

# takoctl is an executable of its own inside the bundle: notarization
# wants every one signed, with the hardened runtime and a timestamp, by the
# same team -- before the app's signature seals it.
sign_bundle(APP, identity)

print(f"built {APP} {VERSION} ({BUILD_NUMBER})")
if adhoc:
    print("signed ad-hoc -- runs here, refused on any other Mac. "
          "scripts/release-macapp.py explains what a shippable build needs.")
else:
    print(f"signed with {identity}")
