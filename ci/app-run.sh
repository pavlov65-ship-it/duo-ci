# Sourced after bounded.sh and log(): the app must really be installed and running, or the job is red.
# (Runs 51677889527 and 51696520064, 2026-12-25: the only iOS 26 runtime that stayed up was older than the app's
# minimum, the install was refused, every launch failed, 12 pictures of the Home Screen, job green.)
RUN_FAILS=0; APP_PID=""

min_os() {  # built .app: its MinimumOSVersion; fails when the app doesn't say
  python3 -I -c 'import plistlib,sys;print(plistlib.load(open(sys.argv[1]+"/Info.plist","rb"))["MinimumOSVersion"])' "$1"
}

ver_ge() {  # A B: version A >= B
  python3 -I -c 'import sys
a,b=([int(x) for x in v.split(".")]+[0,0,0] for v in sys.argv[1:3]); sys.exit(0 if a[:3]>=b[:3] else 1)' "$1" "$2"
}

install_app() {  # udid app bundle: exits 5 when the app is not on the device afterwards
  local try
  for try in 1 2; do
    if SIMCTL_LIMIT=300 simctl install "$1" "$2" 2>&1 | tee -a "$OUT/run.log" >&2; [ "${PIPESTATUS[0]}" = 0 ] \
      && bounded 60 xcrun simctl get_app_container "$1" "$3" app >/dev/null 2>&1; then log "installed $3"; return 0; fi
    log "install failed (try $try)"; sleep 5
  done
  log "FAIL: $3 does not install on this simulator, nothing can be tested"; exit 5
}

launch_app() {  # udid bundle args...: sets APP_PID; two tries, then counts a failure
  local udid="$1" bundle="$2" try res; shift 2; APP_PID=""
  for try in 1 2; do
    res="$(simctl launch "$udid" "$bundle" "$@" 2>&1)"
    APP_PID="$(echo "$res" | sed -nE "s/^$bundle: ([0-9]+)\$/\1/p" | tail -n 1)"
    [ -n "$APP_PID" ] && return 0
    log "launch failed (try $try): $(echo "$res" | tail -n 4 | tr '\n' ' ' | cut -c1-400)"
    simctl terminate "$udid" "$bundle" >/dev/null 2>&1; sleep 5
  done
  RUN_FAILS=$((RUN_FAILS+1)); return 1
}

still_running() {  # what: simulator processes are host processes; a crash or a rebooted simulator counts as a failure
  [ -n "$APP_PID" ] || return 1  # the failed launch is counted already
  kill -0 "$APP_PID" 2>/dev/null && return 0
  log "FAIL: the app is not running any more: $1"; RUN_FAILS=$((RUN_FAILS+1)); return 1
}

finish_run() {  # last line of a capture script
  [ "$RUN_FAILS" = 0 ] || { log "FAIL: $RUN_FAILS launches failed or ended early, the pictures are not proof"; exit 6; }
  log "app ran in every scene"
}
