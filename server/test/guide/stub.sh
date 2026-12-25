#!/bin/sh
# Every program the guide runs on a Mac, pretending. The name it's called by says which one it is.
# What the pretend Mac is like is in the files of $FAKE_MAC/state: one that's there means yes.
# An agent's own program gets none of this in its environment, so it's found from where this file is.
export FAKE_MAC=${FAKE_MAC:-$(dirname "$(readlink "$0")")}
S=$FAKE_MAC/state
APPS=$FAKE_MAC/apps
me=$(basename "$0")
echo "$me $*" >> "$FAKE_MAC/calls"
# In a session of its own: the App Store doesn't stop when the guide's window closes.
later() { perl -MPOSIX -e 'setsid; exec @ARGV' /bin/sh -c "sleep ${WAIT:-0.3}; $1" >/dev/null 2>&1 </dev/null & }
case $me in
  sw_vers) [ -f "$S/hangs" ] && sleep 8; cat "$S/macos" ;;
  df) echo "Filesystem 1024-blocks Used Available"; echo "/dev/disk3s5 1 1 $(cat "$S/free")000000 1% /" ;;
  id) if [ "$1" = -F ]; then echo "Sam Rivers"; else exec /usr/bin/id "$@"; fi ;;
  pmset) echo " -InternalBattery-0 (id=1) 80%; charged" ;;
  defaults) exit 1 ;;
  afplay | caffeinate) ;;
  curl) [ -f "$S/curl-wrong" ] || exit 6; while [ "$1" != -o ]; do shift; done; echo "not it" > "$2"; printf 1000 ;;
  xcode-select) if [ -f "$S/xcode-chosen" ]; then echo "$APPS/Xcode.app/Contents/Developer"; else echo /Library/Developer/CommandLineTools; fi ;;
  xcodegen) [ "$1" = --version ] && echo "Version: 2.49.1"; exit 0 ;;
  plutil) if [ "$2" = IDEProvisioningTeamByIdentifier ]; then [ -f "$S/teams" ] && cat "$S/teams" || exit 1; else exec /usr/bin/plutil "$@"; fi ;;
  security) if [ "$1" = cms ]; then echo "<key>ExpirationDate</key> <date>$(cat "$S/expires")</date>"; fi ;;
  npm)
    [ -f "$S/npm-fails" ] && { echo "npm error network"; exit 1; }
    mkdir -p node_modules/@anthropic-ai/claude-agent-sdk && echo '{}' > node_modules/.package-lock.json ;;
  open)
    case "$*" in
      *id497799835*) mkdir "$APPS/Xcode.appdownload"; [ -f "$S/xcode-stuck" ] || later "rmdir '$APPS/Xcode.appdownload'; mkdir -p '$APPS/Xcode.app/Contents/Developer'" ;;
      *id1475387142*) later "ln -s '$FAKE_MAC/stub.sh' '$FAKE_MAC/bin/tailscale'" ;;
      "-a Tailscale") later "touch '$S/ts-on'; sleep 0.3; touch '$S/ts-phone'" ;;
      *login.tailscale.com*) later "touch '$S/ts-approved'" ;;
      *DeviceHub.app*) [ ! -f "$S/no-window" ] ;;
      *Xcode.app) later "touch '$S/license'; [ -f '$S/teams' ] || cp '$S/account' '$S/teams'" ;;
    esac ;;
  tailscale|Tailscale)
    host=sams-macbook-air.tail1234.ts.net
    case "$*" in
      "status --json")
        on=NeedsLogin; [ -f "$S/ts-on" ] && on=Running
        phone=; [ -f "$S/ts-phone" ] && phone='"k":{"OS":"iOS","HostName":"sams-iphone","Online":true,"UserID":7}'
        certs=null; [ -f "$S/ts-approved" ] && certs="[\"$host\"]"
        echo "{\"BackendState\":\"$on\",\"Self\":{\"DNSName\":\"$host.\",\"UserID\":7},\"CertDomains\":$certs,\"Peer\":{$phone}}" ;;
      "serve status --json") [ -f "$S/served" ] && cat "$S/served" || echo "{}" ;;
      serve\ --bg*)
        if [ ! -f "$S/ts-approved" ]; then
          printf '\nServe is not enabled on your tailnet.\nTo enable, visit:\n\n         https://login.tailscale.com/f/serve?node=abc123\n\n'
          while [ ! -f "$S/ts-approved" ]; do sleep 0.1; done
          echo Success.
        fi
        for port; do :; done
        at=443; case "$*" in *--https=*) at=$(echo "$*" | sed -E 's/.*--https=([0-9]+).*/\1/') ;; esac
        echo "{\"TCP\":{\"$at\":{\"HTTPS\":true}},\"Web\":{\"$host:$at\":{\"Handlers\":{\"/\":{\"Proxy\":\"http://127.0.0.1:$port\"}}}}}" > "$S/served"
        echo "Available within your tailnet:" ;;
    esac ;;
  xcodebuild)
    case "$*" in
      -version) if [ -f "$S/license" ]; then echo "Xcode $(cat "$S/xcode-version")"; echo "Build version 27D1"; else echo "You have not agreed to the Xcode license agreements." >&2; exit 69; fi ;;
      -checkFirstLaunchStatus) [ -f "$S/license" ] ;;
      "-showComponent MetalToolchain") [ -f "$S/metal" ] && echo "Status: installed" || echo "Status: uninstalled" ;;
      "-downloadPlatform iOS")
        [ -f "$S/ios-fails" ] && { rm "$S/ios-fails"; echo "error: no route"; exit 70; }
        printf 'Downloading iOS 27.3 Simulator: 34.2%% (2.7 GB of 8.0 GB)\r'; sleep "${SLOW:-0.4}"; printf '100.0%%\n'; touch "$S/ios" ;;
      "-downloadComponent MetalToolchain") sleep 0.2; touch "$S/metal" ;;
      *test-without-building*)
        # Each run takes the next line of what's wrong with the simulator: the log's words, or nothing when it's well.
        said=$(head -1 "$S/tests"); sed -i '' 1d "$S/tests"
        [ -z "$said" ] || { printf '%b\n' "$said"; exit 65; } ;;
      *build*)
        dd=$(echo "$*" | sed -E 's/.*-derivedDataPath (.*) -configuration.*/\1/')
        if [ -s "$S/build-fails" ]; then sleep "${SLOW:-0}"; head -1 "$S/build-fails" >&2; sed -i '' 1d "$S/build-fails"; exit 65; fi
        sleep "${SLOW:-0.2}"
        for kind in iphoneos iphonesimulator; do
          mkdir -p "$dd/Build/Products/Debug-$kind/Agent.app"; : > "$dd/Build/Products/Debug-$kind/Agent.app/embedded.mobileprovision"
          printf '<?xml version="1.0"?><plist version="1.0"><dict><key>CFBundleIdentifier</key><string>com.sam.robin.agent</string></dict></plist>' > "$dd/Build/Products/Debug-$kind/Agent.app/Info.plist"
        done ;;
    esac ;;
  xcrun)
    case "$*" in
      "simctl list runtimes") echo "== Runtimes =="; [ -f "$S/ios" ] && echo "iOS 27.3 (27.3 - 24D1) - com.apple.CoreSimulator.SimRuntime.iOS-27-3" ;;
      "simctl list devices"*) [ -f "$S/simulators" ] && exec cat "$S/simulators"; echo "-- iOS 27.3 --"; echo "    iPhone 18 (11111111-2222-3333-4444-555555555555) (Booted) " ;;
      "simctl keychain"*) ;;
      "simctl get_app_container"*) [ -f "$S/sim-host" ] && [ "$5" = data ] && echo "$FAKE_MAC" || exit 1 ;;
      "simctl spawn"*"defaults read"*brain.host) cat "$S/sim-host" ;;
      "simctl spawn"*"defaults write"*brain.host*) echo "$8" > "$S/sim-host" ;;
      "simctl openurl"*) node "$FAKE_MAC/phone.mjs" "$4" >/dev/null 2>&1 </dev/null & ;;
      "devicectl list devices"*)
        for out; do :; done
        [ -f "$S/iphone" ] || { echo '{"result":{"devices":[]}}' > "$out"; [ -f "$S/iphone-comes" ] && later "mv '$S/iphone-comes' '$S/iphone'"; exit 0; }
        mode=disabled; [ -f "$S/developer" ] && mode=enabled
        [ -f "$S/developer" ] || later "touch '$S/developer'"
        sed "s/MODE/$mode/g" "$S/iphone" > "$out" ;;
      "devicectl device install app"*) [ -f "$S/install-fails" ] && { rm "$S/install-fails"; echo "The device was locked" >&2; exit 1; }; exit 0 ;;
      "devicectl device process launch"*)
        if [ -f "$S/untrusted" ]; then
          # Trusted after a few looks, unless it says "stays".
          grep -q stays "$S/untrusted" || { echo x >> "$S/untrusted"; [ "$(wc -l < "$S/untrusted")" -gt 3 ] && rm "$S/untrusted"; }
          echo "ERROR: the profile has not been explicitly trusted by the user" >&2; exit 1
        fi
        [ -f "$S/locked" ] && { echo "ERROR: the device was locked" >&2; exit 1; }
        [ -f "$S/no-payload" ] && { echo "ERROR: unknown option" >&2; exit 64; }
        link=$(echo "$*" | sed -E 's/.*--payload-url ([^ ]+).*/\1/')
        [ -f "$S/deaf" ] || node "$FAKE_MAC/phone.mjs" "$link" >/dev/null 2>&1 </dev/null & ;;
    esac ;;
  launchctl)
    pid=$(cat "$S/launchd" 2>/dev/null)
    begin() {
      dir=$(/usr/bin/plutil -extract WorkingDirectory raw -o - "$S/service.plist")
      ( cd "$dir" && exec node --no-warnings server.ts >> logs/server.log 2>&1 </dev/null ) & echo $! > "$S/launchd"
    }
    case $1 in
      print) [ -n "$pid" ] ;;
      bootstrap) [ -f "$S/launchd-fails" ] && exit 5; cp "$3" "$S/service.plist"; begin ;;
      bootout) [ -n "$pid" ] && kill "$pid" 2>/dev/null; rm -f "$S/launchd"; [ -n "$pid" ] ;;
      kickstart) kill "$pid" 2>/dev/null; sleep 0.3; begin ;;
    esac ;;
  codex) if [ "$1" = --version ]; then echo "codex-cli 0.179.0"; else exec node "$FAKE_MAC/codex.mjs"; fi ;;
  agy) case "$*" in --version) echo "agy 1.9.0" ;; login) later "touch '$S/agy'" ;; "login --status") [ -f "$S/agy" ] ;; esac ;;
esac
