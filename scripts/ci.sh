#!/bin/bash
# tako — Terminal emulator CI stages
# Copyright (c) 2026 Alexander Panasenko
# Contact: alex@prod.codes
# Author: https://prod.codes/about/
# Project: https://github.com/alex09x/tako
# SPDX-License-Identifier: MIT
#
# The full LAN quality gates run through scripts/mac-remote.sh by default.
# Hosted CI uses explicit local execution and the test-only stages below.
#
#   export TAKO_MAC=user@test-mac.local
#   scripts/ci.sh                 # every stage
#   scripts/ci.sh rust swift      # only those stages
#   scripts/ci.sh --local swift-tests
#
# Test-only stages (no coverage or clippy gate): cli-tests,
# python-tests, swift-tests, macapp-tests, prebuilt-build (one shared app build;
# TAKO_PREBUILT_DIR makes macapp-, macapp-e2e- and persist-e2e-tests use it), ios-unit-tests,
# macos-ui-build (the UI runner and host once; TAKO_UI_PRODUCTS makes macos-ui-tests run them), macos-ui-tests,
# macapp-e2e-tests, persist-e2e-tests, ios-simtest. They retain full
# logs under target/ci-logs, reject empty runs, and show hardware skips.
# They do not replace the full LAN gates or produce release artifacts.
#
# The engine and its terminal views come from the tako-core release
# swift/Package.swift pins; they are tested in tako-core, not here.
#
# For a change, run only what it touches with scripts/check.sh (Swift test
# filters, e2e scenarios, no coverage); this script is the full run, kept
# for releases and wide changes.
#
# Stages, in order:
#   cli      clippy and tests for takoctl (CLI/MCP/hooks)
#   swift    the Swift package under its gate (TakoKit, the shim and the app
#            directories covered so far, every file >= 80%)
#   apps     build Tako.app, run its self-test and drive it with real input
#            (scripts/e2e-macapp.sh), the iOS scenarios and walkthrough, and
#            the iOS app under its gate
#   persist  run the complete session persistence suite (scripts/e2e-persist.sh)
#   uitest   run the XCUITest accessibility and UI test suite (scripts/uitest.sh)
set -euo pipefail
cd "$(dirname "$0")/.."

run_local=0
if [ "${1:-}" = --local ]; then
    run_local=1
    shift
fi
stages=("$@")
[ ${#stages[@]} -gt 0 ] || stages=(cli swift apps persist uitest)

# Every byte the command prints goes to target/ci-logs/NAME.log, which the
# completion checks below read. The console shows start/end, a sparse
# heartbeat, summaries and failures (scripts/ci_log.py); TAKO_CI_VERBOSE=1
# shows everything live. The status is the command's own.
ci_logged() {
    local name="$1"
    shift
    mkdir -p target/ci-logs
    python3 scripts/ci_log.py --log "target/ci-logs/$name.log" --label "$name" -- "$@"
}

ci_require() {
    if ! grep -Eq -- "$2" "target/ci-logs/$1.log"; then
        echo "FAIL: $1 lacks completion evidence: $2" >&2
        exit 1
    fi
}

# The stage's app: installed from TAKO_PREBUILT_DIR (one build of this commit,
# checked against this checkout, toolchain and SDK, resealed under the stage's
# bundle id) or, without it, built here as before.
ci_app_build() {
    if [ -n "${TAKO_PREBUILT_DIR:-}" ]; then
        ci_logged "$1" python3 scripts/prebuilt.py install "$TAKO_PREBUILT_DIR" \
            --app-dir "$TAKO_APP_DIR" --bundle-id "$TAKO_BUNDLE_ID" --require-zmx
        ci_require "$1" '^prebuilt: installed '
    else
        ci_logged "$1" python3 scripts/build-macapp.py
    fi
}

ci_simulator_name() {
    xcrun simctl list devices available --json | python3 -c '
import json, sys
for runtime, devices in sorted(json.load(sys.stdin)["devices"].items(), reverse=True):
    if ".iOS-" in runtime:
        for device in devices:
            if device.get("isAvailable") and device["name"].startswith("iPhone"):
                print(device["name"])
                sys.exit(0)
sys.exit("FAIL: no available iPhone simulator")
'
}

ci_test_stage() {
    local stage="$1" result_dir destination device_id mode
    # Each standard hosted arm64 VM has 7 GB. Bound compiler/test fan-out;
    # swiftc is called directly by the native app builder, outside SwiftPM.
    export CARGO_BUILD_JOBS=2 RUST_TEST_THREADS=2
    export TAKO_CODESIGN_IDENTITY=- PROD_CODE_LOCAL=1
    mkdir -p target/ci-bin
    cat > target/ci-bin/swiftc <<'SH'
#!/bin/bash
exec /usr/bin/xcrun swiftc -j 2 "$@"
SH
    chmod +x target/ci-bin/swiftc
    export PATH="$PWD/target/ci-bin:$PATH"
    echo "== $stage (test-only; full LAN quality gates are separate)"
    case "$stage" in
        prebuilt-build)
            # The one build the app, e2e and persistence stages share: the app
            # with takoctl and zmx under a neutral id, and the e2e runner.
            export TAKO_WITH_ZMX=1 TAKO_BUNDLE_ID=com.tako-core.terminal.prebuilt
            TAKO_APP_DIR="$(python3 scripts/app_locations.py dir macapp-prebuilt)"
            export TAKO_APP_DIR
            python3 scripts/app_locations.py check-app "$TAKO_APP_DIR/Tako.app"
            ci_logged "$stage-app" python3 scripts/build-macapp.py
            ci_logged "$stage-runner" ./scripts/e2e-macapp.sh --compile-only
            rm -rf target/prebuilt
            ci_logged "$stage" python3 scripts/prebuilt.py pack --app "$TAKO_APP_DIR/Tako.app" \
                --runner target/tako-e2e --out target/prebuilt
            ci_require "$stage" '^prebuilt: packed '
            ;;
        cli-tests)
            ci_logged "$stage" mitts test --locked --no-fail-fast --manifest-path takoctl/Cargo.toml -- --test-threads=2
            ci_require "$stage" 'test result: ok\. [1-9][0-9]* passed'
            ;;
        python-tests)
            ci_logged "$stage" python3 -m unittest discover -s scripts -p 'test_*.py' -v
            ci_require "$stage" '^Ran [1-9][0-9]* tests? in '
            ci_require "$stage" '^OK'
            ;;
        swift-tests)
            # Swift hook/PTY integration tests need the actual CLI too. Reuse
            # the verified producer rather than relying on an operator install.
            if [ -n "${TAKO_PREBUILT_DIR:-}" ]; then
                ci_logged "$stage-cli" python3 scripts/swift_test_cli.py "$TAKO_PREBUILT_DIR"
                ci_require "$stage-cli" '^swift test CLI: verified '
            else
                ci_logged "$stage-cli" mitts build --locked --manifest-path takoctl/Cargo.toml
            fi
            # The session runtime's own protocol, against old and new clients
            # and daemons, is tako-core's to test (tako-session/tests); the
            # app's side of it runs in persist-e2e-tests.
            ci_logged "$stage" python3 scripts/ci-swift-watchdog.py -- \
                ./scripts/swift-test.sh --jobs 2 --no-parallel \
                --enable-xctest --enable-swift-testing
            ci_require "$stage" "Test Case .* passed"
            ci_require "$stage" 'Test run with [1-9][0-9]* tests?( in [0-9]+ suites?)? passed after'
            # The existing gate tracks the root XCTest and Swift Testing
            # summaries: a process that stops its run loop can exit zero.
            python3 - <<'PY'
import pathlib, runpy, sys
tracker = runpy.run_path("scripts/swift-coverage-gate.py")["TestCompletionTracker"]()
for line in pathlib.Path("target/ci-logs/swift-tests.log").read_text().splitlines():
    tracker.feed_line(line)
if not (tracker.finished and tracker.xctest_completed and tracker.swift_testing_completed):
    sys.exit("FAIL: both full Swift test runners must finish")
PY
            ;;
        macapp-tests)
            # Keep the default bundled session runtime: the released one,
            # checked against its pinned hash (scripts/session_runtime.py).
            export TAKO_WITH_ZMX=1
            export TAKO_BUNDLE_ID=com.tako-core.terminal.ci
            # Off any external volume (scripts/app_locations.py).
            TAKO_APP_DIR="$(python3 scripts/app_locations.py dir macapp-ci)"
            export TAKO_APP_DIR
            python3 scripts/app_locations.py check-app "$TAKO_APP_DIR/Tako.app"
            ci_app_build macapp-build
            ci_logged "$stage" env APP="$TAKO_APP_DIR/Tako.app" ./scripts/selftest-macapp.sh
            ci_require "$stage" '^macapp self-test: ok$'
            ci_logged server-host python3 scripts/server-host-check.py "$TAKO_APP_DIR/Tako.app"
            ci_require server-host '^server host: ok$'
            ;;
        macapp-e2e-tests)
            export TAKO_WITH_ZMX=1 TAKO_BUNDLE_ID=com.tako-core.terminal.e2e
            TAKO_APP_DIR="$(python3 scripts/app_locations.py dir macapp-e2e)"
            export TAKO_APP_DIR
            python3 scripts/app_locations.py check-app "$TAKO_APP_DIR/Tako.app"
            ci_app_build macapp-e2e-build
            ci_logged "$stage" ./scripts/e2e-macapp.sh
            ci_require "$stage" '^ok '
            ci_require "$stage" '^tako e2e: ok$'
            ;;
        macapp-e2e-shard)
            # One shard (TAKO_E2E_SHARD=I/N) of the runner's default scenarios
            # (scripts/e2e_shards.py); every assigned one must finish ok once.
            [[ "${TAKO_E2E_SHARD:-}" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]] || { echo 'FAIL: TAKO_E2E_SHARD must be I/N' >&2; exit 2; }
            export TAKO_WITH_ZMX=1 TAKO_BUNDLE_ID=com.tako-core.terminal.e2e
            TAKO_APP_DIR="$(python3 scripts/app_locations.py dir macapp-e2e)"
            export TAKO_APP_DIR
            python3 scripts/app_locations.py check-app "$TAKO_APP_DIR/Tako.app"
            ci_app_build macapp-e2e-build
            ci_logged "$stage-runner" ./scripts/e2e-macapp.sh --compile-only
            target/tako-e2e --list > target/e2e-registry.txt
            python3 scripts/e2e_shards.py plan --list target/e2e-registry.txt \
                --shards "${TAKO_E2E_SHARD#*/}" | tee target/ci-logs/$stage-plan.log
            python3 scripts/e2e_shards.py assign --list target/e2e-registry.txt --shard "$TAKO_E2E_SHARD" \
                > target/e2e-shard.txt
            names=()
            while IFS= read -r name; do [ -n "$name" ] && names+=("$name"); done < target/e2e-shard.txt
            # An empty shard must never reach the runner: no names means all of them.
            [ ${#names[@]} -gt 0 ] || { echo "FAIL: shard $TAKO_E2E_SHARD has no scenarios" >&2; exit 2; }
            echo "== shard $TAKO_E2E_SHARD: ${#names[@]} scenarios: ${names[*]}"
            ci_logged "$stage" ./scripts/e2e-macapp.sh "${names[@]}"
            ci_logged "$stage-check" python3 scripts/e2e_shards.py check --list target/e2e-registry.txt \
                --shard "$TAKO_E2E_SHARD" --log "target/ci-logs/$stage.log"
            ci_require "$stage" '^tako e2e: ok$'
            ;;
        persist-e2e-tests)
            TAKO_TEST_OLD_ZMX=$(python3 scripts/session_runtime.py --legacy-fixture)
            export TAKO_TEST_OLD_ZMX
            # All isolated persistence scenarios in the driver registry,
            # including the newer recovery, grouping and appearance cases.
            persist=(persist-live persist-session-watch persist-gone persist-close persist-cancel
                persist-close-asks persist-close-quit persist-second-owner persist-reflow
                persist-workspaces persist-missing-layout persist-damaged-record
                persist-damaged-placeholder persist-lost-workspaces persist-workspace-archive
                persist-crash persist-screen-archive persist-layout-archive persist-legacy-upgrade
                persist-name-collision persist-agent-conversation persist-sidebar-workspace-move
                persist-partial-group persist-empty-workspace-group persist-task-workspace-group
                persist-intentional-windows persist-assign-selected persist-inactive-recovery-group
                persist-cross-window-workspace-move persist-legacy-window-choice
                persist-legacy-workspace-choice persist-sidebar-long-list persist-scoped-appearance)
            # One shard (TAKO_PERSIST_SHARD=I/N) of them, dealt by
            # scripts/e2e/persist-durations.json, or all when unset.
            if [ -n "${TAKO_PERSIST_SHARD:-}" ]; then
                [[ "$TAKO_PERSIST_SHARD" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]] || { echo 'FAIL: TAKO_PERSIST_SHARD must be I/N' >&2; exit 2; }
                mkdir -p target/ci-logs
                printf 'default %s\n' "${persist[@]}" > target/persist-registry.txt
                python3 scripts/e2e_shards.py plan --list target/persist-registry.txt \
                    --durations scripts/e2e/persist-durations.json --shards "${TAKO_PERSIST_SHARD#*/}" \
                    | tee target/ci-logs/$stage-plan.log
                python3 scripts/e2e_shards.py assign --list target/persist-registry.txt \
                    --durations scripts/e2e/persist-durations.json --shard "$TAKO_PERSIST_SHARD" > target/persist-shard.txt
                persist=()
                while IFS= read -r name; do [ -n "$name" ] && persist+=("$name"); done < target/persist-shard.txt
                [ ${#persist[@]} -gt 0 ] || { echo "FAIL: persist shard $TAKO_PERSIST_SHARD has no scenarios" >&2; exit 2; }
                echo "== persist shard $TAKO_PERSIST_SHARD: ${#persist[@]} scenarios: ${persist[*]}"
            fi
            ci_logged "$stage" ./scripts/e2e-persist.sh "${persist[@]}"
            ci_require "$stage" '^ok +persist-'
            ci_require "$stage" '^tako e2e: ok$'
            if [ -n "${TAKO_PERSIST_SHARD:-}" ]; then
                ci_logged "$stage-check" python3 scripts/e2e_shards.py check --list target/persist-registry.txt \
                    --durations scripts/e2e/persist-durations.json --shard "$TAKO_PERSIST_SHARD" \
                    --log "target/ci-logs/$stage.log"
            fi
            ;;
        ios-simtest)
            python3 scripts/app_locations.py check-source "$stage"
            export TAKO_SIM_DEVICE="${TAKO_SIM_DEVICE:-$(ci_simulator_name)}"
            ci_logged "$stage" python3 scripts/simtest.py
            ci_require "$stage" '\[simtest\] [1-9][0-9]*/[1-9][0-9]* scenarios passed'
            ci_logged ios-coverage python3 scripts/ios-coverage-gate.py
            ci_require ios-coverage '^ok +[0-9]'
            ;;
        ios-unit-tests)
            # This Xcode project takes TakoCoreUI from the pinned tako-core
            # package; xcodebuild resolves and checks it.
            python3 scripts/app_locations.py check-source "$stage"
            ./scripts/ios-project.sh
            if [ -n "${TAKO_SIM_DEVICE:-}" ]; then
                destination="platform=iOS Simulator,name=$TAKO_SIM_DEVICE"
            else
                # Hosted image device names change; select an available iPhone
                # by UUID, without relying on a developer's personal simulator.
                device_id=$(xcrun simctl list devices available --json | python3 -c '
import json, sys
devices = json.load(sys.stdin)["devices"]
for runtime, phones in sorted(devices.items(), reverse=True):
    if ".iOS-" in runtime:
        for phone in phones:
            if phone.get("isAvailable") and phone["name"].startswith("iPhone"):
                print(phone["udid"])
                sys.exit(0)
sys.exit("FAIL: no available iPhone simulator")
')
                destination="platform=iOS Simulator,id=$device_id"
            fi
            echo "== iOS unit destination: $destination"
            ios_derived="$(python3 scripts/app_locations.py dir ci-ios-derived)"
            python3 scripts/app_locations.py check-app "$ios_derived"
            result_dir=$(mktemp -d target/ci-ios.XXXXXX)
            ci_logged "$stage" xcodebuild test -project ios/TakoCore.xcodeproj -onlyUsePackageVersionsFromResolvedFile \
                -scheme TakoCore -configuration Debug -jobs 2 \
                -destination "$destination" \
                -parallel-testing-enabled NO -maximum-concurrent-test-simulator-destinations 1 \
                -derivedDataPath "$ios_derived" -resultBundlePath "$result_dir/tests.xcresult" \
                -only-testing:TakoCoreUnitTests CODE_SIGNING_ALLOWED=NO DEVELOPMENT_TEAM=
            ci_require "$stage" 'Test Case .* passed'
            ci_require "$stage" '\*\* TEST SUCCEEDED \*\*'
            ;;
        macos-ui-build)
            # The UI test runner and its host built once, for the shards of
            # macos-ui-tests to run without building (TAKO_UI_PRODUCTS).
            export TAKO_WITH_ZMX=1
            export TAKO_BUNDLE_ID=com.tako-core.terminal.uitest
            export TAKO_APP_DIR=target/macapp-uitest
            ui_derived="$(python3 scripts/app_locations.py dir ci-uitest-derived)"
            python3 scripts/app_locations.py check-app "$ui_derived"
            rm -rf "$ui_derived/Build/Products"
            ci_logged "$stage" xcodebuild build-for-testing \
                -project macos_uitests/TakoUITests.xcodeproj -scheme TakoUITests-Run \
                -destination platform=macOS -jobs 2 -derivedDataPath "$ui_derived"
            if grep -q 'placeholder host app was kept' "target/ci-logs/$stage.log"; then
                echo 'FAIL: Xcode kept the placeholder host app' >&2
                exit 1
            fi
            ci_require "$stage" '\*\* TEST BUILD SUCCEEDED \*\*'
            # The products only (the runner, its xctestrun and the host copied
            # in as TakoCore.app), relative to DerivedData: a shard unpacks
            # them into its own. Intermediates stay behind. Exactly one
            # xctestrun, so a stale one from another scheme is never shipped.
            runs=()
            for f in "$ui_derived"/Build/Products/*.xctestrun; do [ -f "$f" ] && runs+=("$f"); done
            [ ${#runs[@]} -eq 1 ] || { echo "FAIL: the UI build left ${#runs[@]} xctestrun files, not one" >&2; exit 1; }
            # The commit they were built from travels with them (a mirror
            # without .git names it in TAKO_EXPECTED_SOURCE_SHA).
            built_from=${TAKO_EXPECTED_SOURCE_SHA:-$(git rev-parse HEAD 2>/dev/null || true)}
            [ -n "$built_from" ] || { echo 'FAIL: the source commit is unknown; set TAKO_EXPECTED_SOURCE_SHA' >&2; exit 2; }
            printf '%s\n' "$built_from" > "$ui_derived/Build/Products/tako-source-commit"
            tar -C "$ui_derived" -cf target/ui-products.tar Build/Products
            ls -l target/ui-products.tar
            ;;
        macos-ui-tests)
            python3 scripts/app_locations.py check-source "$stage"
            export TAKO_WITH_ZMX=1
            export TAKO_BUNDLE_ID=com.tako-core.terminal.uitest
            export TAKO_APP_DIR=target/macapp-uitest
            # Xcode enables Automation Mode when tests start. Disabled at
            # rest is valid if the host permits activation without a prompt.
            # The -Run scheme enables
            # discovery of the inherited UI suites as well as our journeys.
            mode=$(/usr/bin/automationmodetool 2>&1)
            printf '%s\n' "$mode"
            if [[ "$mode" == *"Automation Mode is disabled"* && "$mode" != *"DOES NOT REQUIRE user authentication"* ]]; then
                echo 'FAIL: enabling Automation Mode requires authentication; no XCUITest executed' >&2
                exit 3
            fi
            result_dir=$(mktemp -d target/ci-ui.XXXXXX)
            # One shard (TAKO_UI_SHARD=I/N) of the test classes
            # (scripts/uitest_shards.py), or all of them when unset.
            only=()
            if [ -n "${TAKO_UI_SHARD:-}" ]; then
                [[ "$TAKO_UI_SHARD" =~ ^[1-9][0-9]*/[1-9][0-9]*$ ]] || { echo 'FAIL: TAKO_UI_SHARD must be I/N' >&2; exit 2; }
                mkdir -p target/ci-logs
                python3 scripts/uitest_shards.py plan --shards "${TAKO_UI_SHARD#*/}" | tee target/ci-logs/$stage-plan.log
                python3 scripts/uitest_shards.py assign --shard "$TAKO_UI_SHARD" > target/uitest-shard.txt
                while IFS= read -r arg; do [ -n "$arg" ] && only+=("$arg"); done < target/uitest-shard.txt
                # No -only-testing arguments would run every class.
                [ ${#only[@]} -gt 0 ] || { echo "FAIL: UI shard $TAKO_UI_SHARD has no classes" >&2; exit 2; }
                echo "== UI shard $TAKO_UI_SHARD: ${#only[@]} classes"
            fi
            # What xcodebuild runs: the scheme, built here, or with
            # TAKO_UI_PRODUCTS (macos-ui-build's archive of this commit) that
            # archive's own xctestrun, unpacked where this run alone uses it
            # and removed when the stage ends. Either way the host and runner
            # run from a DerivedData that is checked, never Xcode's default,
            # which a user setting or link may put on a volume.
            if [ -n "${TAKO_UI_PRODUCTS:-}" ]; then
                [ -f "$TAKO_UI_PRODUCTS" ] || { echo "FAIL: no UI products at $TAKO_UI_PRODUCTS" >&2; exit 2; }
                ui_derived=$(mktemp -d "$PWD/target/ci-ui-products.XXXXXX")
                trap 'rm -rf "$ui_derived"' EXIT
                python3 scripts/app_locations.py check-app "$ui_derived"
                tar -C "$ui_derived" -xf "$TAKO_UI_PRODUCTS"
                built_from=$(cat "$ui_derived/Build/Products/tako-source-commit" 2>/dev/null || true)
                here=${TAKO_EXPECTED_SOURCE_SHA:-$(git rev-parse HEAD 2>/dev/null || true)}
                [ -n "$here" ] && [ "$built_from" = "$here" ] \
                    || { echo "FAIL: the UI products were built from ${built_from:-an unknown commit}, not ${here:-an unknown one}" >&2; exit 2; }
                xctestrun=()
                for f in "$ui_derived"/Build/Products/*.xctestrun; do [ -f "$f" ] && xctestrun+=("$f"); done
                [ ${#xctestrun[@]} -eq 1 ] || { echo "FAIL: the UI products hold ${#xctestrun[@]} xctestrun files, not one" >&2; exit 2; }
                run=(test-without-building -xctestrun "${xctestrun[0]}")
                succeeded='\*\* TEST EXECUTE SUCCEEDED \*\*'
            else
                ui_derived="$(python3 scripts/app_locations.py dir ci-uitest-derived)"
                python3 scripts/app_locations.py check-app "$ui_derived"
                run=(test -project macos_uitests/TakoUITests.xcodeproj -scheme TakoUITests-Run -jobs 2)
                succeeded='\*\* TEST SUCCEEDED \*\*'
            fi
            ci_logged "$stage" python3 scripts/gui_lock.py -- \
                python3 scripts/ci-swift-watchdog.py \
                --diagnostics-dir target/ci-logs/mac-ui-stall -- xcodebuild "${run[@]}" \
                -destination platform=macOS -parallel-testing-enabled NO \
                -derivedDataPath "$ui_derived" -resultBundlePath "$result_dir/tests.xcresult" ${only[@]+"${only[@]}"}
            if grep -q 'placeholder host app was kept' "target/ci-logs/$stage.log"; then
                echo 'FAIL: Xcode kept the placeholder host app' >&2
                exit 1
            fi
            ci_require "$stage" '^Test Case .* passed'
            ci_require "$stage" "$succeeded"
            if [ -n "${TAKO_UI_SHARD:-}" ]; then
                ci_logged "$stage-check" python3 scripts/uitest_shards.py check --shard "$TAKO_UI_SHARD" \
                    --log "target/ci-logs/$stage.log"
            fi
            ;;
    esac
}

script=$'set -euo pipefail\n'
script+="$(declare -f ci_logged ci_require ci_app_build ci_simulator_name ci_test_stage)"
for stage in "${stages[@]}"; do
    case "$stage" in
        prebuilt-build|macapp-e2e-shard|cli-tests|python-tests|swift-tests|macapp-tests|ios-unit-tests|macos-ui-build|macos-ui-tests|macapp-e2e-tests|persist-e2e-tests|ios-simtest)
            script+=$'\n'
            script+="ci_test_stage $stage" ;;
        cli) script+="
echo '== cli'
mitts clippy --manifest-path takoctl/Cargo.toml -- -D warnings
mitts test --manifest-path takoctl/Cargo.toml" ;;
        swift) script+="
echo '== swift'
python3 scripts/swift-coverage-gate.py --module TakoKit --module TakoApp/_TakoShim \\
    --module TakoApp/Helpers --module TakoApp/Features/QuickTerminal \\
    --module 'TakoApp/Features/Secure Input' --module 'TakoApp/Features/Global Keybinds' \\
    --module TakoApp/Features/Services --module TakoApp/Features/Splits \\
    --module TakoApp/Features/About --module TakoApp/Features/Settings \\
    --module TakoApp/Features/ClipboardConfirmation --module 'TakoApp/Features/Custom App Icon' \\
    --module 'TakoApp/Features/Command Palette' \\
    --module TakoApp/App --module TakoApp/Features/Terminal" ;;
        apps) script+="
echo '== apps'
python3 scripts/app_locations.py check-source apps
E2E_APP_DIR=\$(python3 scripts/app_locations.py dir macapp-e2e)
TAKO_BUNDLE_ID=com.tako-core.terminal.e2e TAKO_APP_DIR=\"\$E2E_APP_DIR\" python3 scripts/build-macapp.py
APP=\"\$E2E_APP_DIR/Tako.app\" ./scripts/selftest-macapp.sh
APP=\"\$E2E_APP_DIR/Tako.app\" ./scripts/e2e-macapp.sh
python3 scripts/simtest.py
python3 scripts/ios-coverage-gate.py" ;;
        persist) script+="
echo '== persist'
./scripts/e2e-persist.sh" ;;
        uitest) script+="
echo '== uitest'
./scripts/uitest.sh --local" ;;
        *) echo "unknown stage: $stage (see scripts/ci.sh for full LAN and hosted stages)" >&2; exit 2 ;;
    esac
done

# The generated script itself, for scripts/test_ci_stages.py: nothing runs.
if [ "${TAKO_CI_PRINT_SCRIPT:-}" = 1 ]; then
    printf '%s\n' "$script"
    exit 0
fi
if [ "$run_local" -eq 1 ]; then
    export PROD_CODE_LOCAL=1
    exec /bin/bash -c "$script"
fi
exec scripts/mac-remote.sh "$script"
