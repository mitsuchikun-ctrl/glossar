#!/bin/bash
# Glossar build.
#   ./build.sh [release]   build "build/Glossar.app" (Release)
#   ./build.sh debug       Debug build
#   ./build.sh test        ReaderCore unit tests (no network; fixtures only)
#   ./build.sh run         build Release and open it
#   ./build.sh launch-time 5 cold launches (--demo), open -> first frame, median
# Signing: set AIR_SIGN_IDENTITY to a stable identity so the Keychain doesn't prompt after every
# rebuild; without it the app is signed ad hoc.
set -euo pipefail
cd "$(dirname "$0")"

export DEVELOPER_DIR=/Applications/Xcode.app/Contents/Developer
APP="build/Glossar.app"
CMD="${1:-release}"

network_guard() {
    # C14: URLSession (and raw sockets) only under ReaderCore/Providers.
    local hits
    # Exception (Stage 5/6): the EPUB and web-page renderers (Convert/EPUB*, Convert/Web*) may use WKWebView,
    # offline only (they must block every non-local request); no other network API is allowed there.
    # Exception (Stage 7): Update/GitHubUpdateChecker.swift may use URLSession (one GET to GitHub's latest-release
    # API, only when the user clicks Check for Updates).
    hits=$(grep -rnE 'URLSession|import Network|NWConnection|CFNetwork|WKWebView|NSURLConnection' Sources Extensions \
        | grep -v '^Sources/ReaderCore/Providers/' \
        | grep -vE '^Sources/AIReader/Convert/(EPUB|Web)[A-Za-z]*\.swift:[0-9]+:.*WKWebView' \
        | grep -vE '^Sources/ReaderCore/Update/GitHubUpdateChecker\.swift:[0-9]+:.*URLSession' || true)
    if [ -n "$hits" ]; then
        echo "error: network code outside Sources/ReaderCore/Providers (C14):" >&2
        echo "$hits" >&2
        exit 1
    fi
}

l10n_guard() {
    # Every L10n.tr("…") key needs a zh-Hans entry in Sources/AIReader/Localization/L10nZhHans.swift.
    python3 scripts/check_l10n.py || { echo "error: missing translations (see above)" >&2; exit 1; }
}

build_app() {
    local config="$1" swiftcfg="release"
    [ "$config" = "Debug" ] && swiftcfg="debug"
    network_guard
    l10n_guard
    mkdir -p build
    local log="build/swift-build-$config.log" start
    start=$(date +%s)
    if ! swift build -c "$swiftcfg" --product AIReader > "$log" 2>&1; then
        grep -E 'error:' "$log" | head -40 >&2
        echo "error: swift build failed (full log: $log)" >&2
        exit 1
    fi
    # Warnings in our own code fail the build (C1).
    local warnings
    # Share extension (Stage 6): its own executable, wrapped into an .appex below.
    if ! swift build -c "$swiftcfg" --product GlossarShare >> "$log" 2>&1; then
        grep -E 'error:' "$log" | head -40 >&2
        echo "error: swift build of the Share extension failed (full log: $log)" >&2
        exit 1
    fi
    warnings=$(grep -E 'warning:' "$log" | grep -E '/(Sources/(AIReader|ReaderCore)|Extensions)/' | sort -u || true)
    if [ -n "$warnings" ]; then
        echo "$warnings" >&2
        echo "error: warnings in our code (C1)" >&2
        exit 1
    fi
    local bin
    bin="$(swift build -c "$swiftcfg" --show-bin-path)/AIReader"
    rm -rf "$APP"
    mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"
    cp "$bin" "$APP/Contents/MacOS/AIReader"
    [ "$config" = "Release" ] && strip -x "$APP/Contents/MacOS/AIReader"
    cp Resources/Info.plist "$APP/Contents/Info.plist"
    # lproj markers so macOS lists Glossar in System Settings → Language & Region → Applications.
    mkdir -p "$APP/Contents/Resources/en.lproj" "$APP/Contents/Resources/zh-Hans.lproj"
    if [ ! -f Resources/Sample.pdf ]; then
        swift scripts/make_sample_pdf.swift Resources/Sample.pdf >/dev/null
    fi
    cp Resources/Sample.pdf "$APP/Contents/Resources/Sample.pdf"
    # App icon: the dark amber-marble g. Source SVGs in Resources/Icon; rebuild with scripts/make_icns.sh.
    [ -f Resources/AppIcon.icns ] || { echo "error: Resources/AppIcon.icns is missing; run scripts/make_icns.sh" >&2; exit 1; }
    cp Resources/AppIcon.icns "$APP/Contents/Resources/AppIcon.icns"
    local identity="${AIR_SIGN_IDENTITY:--}"
    # Share → Glossar extension, signed before the app (inside-out). App extensions must be sandboxed.
    local appex="$APP/Contents/PlugIns/GlossarShare.appex"
    mkdir -p "$appex/Contents/MacOS"
    cp "$(dirname "$bin")/GlossarShare" "$appex/Contents/MacOS/GlossarShare"
    [ "$config" = "Release" ] && strip -x "$appex/Contents/MacOS/GlossarShare"
    cp Extensions/GlossarShare/Info.plist "$appex/Contents/Info.plist"
    codesign --force --sign "$identity" --entitlements Extensions/GlossarShare/GlossarShare.entitlements "$appex"
    codesign --force --sign "$identity" "$APP"
    echo "Built $APP ($config, $(du -sh "$APP" | cut -f1), $(( $(date +%s) - start )) s, signed: ${AIR_SIGN_IDENTITY:-ad hoc})"
}

# PIDs of app copies this script launched (matched by their --launch-probe argument; nothing else).
probe_pids() {
    ps -axo pid=,args= | awk -v pat=" --launch-probe=$1" -v self="$$" \
        '{ pid = $1; sub(/^ *[0-9]+ /, ""); if (pid != self && index($0, pat) > 0 && $0 !~ /^([^ ]*\/)?(awk|ps|grep) /) print pid }'
}

stop_probe_copies() {
    local p
    for p in $(probe_pids "$1"); do kill "$p" 2>/dev/null || true; done
    for _ in $(seq 1 40); do [ -z "$(probe_pids "$1")" ] && return 0; sleep 0.05; done
    for p in $(probe_pids "$1"); do kill -9 "$p" 2>/dev/null || true; done
}

launch_time() {
    [ -d "$APP" ] || build_app Release
    local probe="$PWD/build/launch-probe.txt"
    local times=() i
    for i in 0 1 2 3 4 5; do
        stop_probe_copies "$probe"
        sleep 1
        rm -f "$probe"
        local t0 t1
        t0=$(python3 -c 'import time; print(int(time.time()*1000))')
        open -n "$APP" --args "--launch-probe=$probe"
        for _ in $(seq 1 100); do [ -s "$probe" ] && break; sleep 0.05; done
        if [ ! -s "$probe" ]; then echo "run $i: no first frame within 5 s" >&2; continue; fi
        t1=$(head -1 "$probe")
        if [ "$i" = 0 ]; then
            echo "first launch after build (signature check, reported separately): $(( t1 - t0 )) ms"
        else
            times+=($(( t1 - t0 )))
            echo "run $i: $(( t1 - t0 )) ms"
        fi
    done
    stop_probe_copies "$probe"
    printf '%s\n' "${times[@]}" | sort -n | awk '{a[NR]=$1} END {if (NR) print "median: " a[int((NR+1)/2)] " ms (open -> first frame, " NR " runs)"}'
}

case "$CMD" in
    release) build_app Release ;;
    debug) build_app Debug ;;
    test)
        network_guard
        l10n_guard
        swift build --build-tests 2>&1 | tail -3
        swift test --skip-build ;;
    run) build_app Release; open "$APP" ;;
    launch-time) launch_time ;;
    *) echo "usage: ./build.sh [release|debug|test|run|launch-time]" >&2; exit 2 ;;
esac
