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
