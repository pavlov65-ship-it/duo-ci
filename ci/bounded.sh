# Sourced by the capture scripts. A simctl call on a busy runner can hang for good (27 min in run
# 47445220594): every call gets a hard limit, the stuck one is killed, logged and skipped.
exec 3>&1  # timeout notices reach the job log even when a call's output is discarded
bounded() {  # seconds command...   (exit 124 on timeout)
  python3 -c 'import subprocess,sys
try: sys.exit(subprocess.run(sys.argv[2:],timeout=float(sys.argv[1])).returncode)
except subprocess.TimeoutExpired:
    sys.stderr.write("timed out after %ss: %s\n"%(sys.argv[1]," ".join(sys.argv[2:6]))); sys.exit(124)' "$@"
}
simctl() {  # simctl subcommand with the default 120 s limit; a timeout is logged
  local rc=0
  bounded "${SIMCTL_LIMIT:-120}" xcrun simctl "$@" || rc=$?
  [ "$rc" = 124 ] && echo "[$(date +%T)] TIMEOUT simctl $1 $2 ${3:-}: skipped" | tee -a "$OUT/run.log" >&3
  return "$rc"
}
stop_recorder() {  # pid: SIGINT lets recordVideo finish its file; kill it if it never does
  kill -INT "$1" 2>/dev/null
  local i=0
  while kill -0 "$1" 2>/dev/null && [ "$i" -lt 60 ]; do sleep 1; i=$((i+1)); done
  kill -0 "$1" 2>/dev/null && { echo "[$(date +%T)] TIMEOUT recordVideo did not finish: killed" | tee -a "$OUT/run.log" >&3; kill -9 "$1" 2>/dev/null; }
  wait "$1" 2>/dev/null
}
