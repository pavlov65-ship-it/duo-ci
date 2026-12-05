# Source after UDID is set, BEFORE `simctl boot`: no simulated hardware keyboard, so a focused text field
# brings up the on-screen keyboard in the shots (the commission keyboard-focus check). Simulator reads the
# global key and the per-device one at boot; a running device keeps its old state, so shut it down first.
no_hw_keyboard() {
  local udid="$1"
  bounded 60 xcrun simctl shutdown "$udid" >/dev/null 2>&1 || true
  defaults write com.apple.iphonesimulator ConnectHardwareKeyboard -bool false
  defaults write com.apple.iphonesimulator DevicePreferences -dict-add "$udid" \
    '<dict><key>ConnectHardwareKeyboard</key><false/></dict>' 2>/dev/null || true
}

# Call AFTER boot. Xcode 27 has no Simulator.app (Device Hub), so the prefs above may not reach the device
# (the Duo kept its hardware keyboard): disconnect it through CoreSimulator directly (ci/sim-hw-keyboard.m).
# Never fatal: the shots go on with whatever keyboard the device has.
soft_keyboard_now() {
  local udid="$1" bin="${TMPDIR:-/tmp}/sim-hw-keyboard" here
  here="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
  [ -x "$bin" ] || clang -fobjc-arc -framework Foundation "$here/sim-hw-keyboard.m" -o "$bin" 2>&1 | tail -n 5
  [ -x "$bin" ] && bounded 60 "$bin" "$udid" off || echo "sim-hw-keyboard: not applied"
}
