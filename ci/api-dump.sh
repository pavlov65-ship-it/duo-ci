#!/bin/bash
# Print the public hinge / fold declarations of the simulator SDK (Apple API only, no app code).
SDK="$(xcrun --sdk iphonesimulator --show-sdk-path)"
for fw in SwiftUICore SwiftUI UIKit; do
  for f in $(find "$SDK/System/Library/Frameworks/$fw.framework" -name 'arm64-apple-ios-simulator.swiftinterface' 2>/dev/null); do
    echo "=== $fw"
    grep -n -i -E -B3 -A1 'hinge|reservedregion|divisionregion|case division|ReservedRegion' "$f" | grep -v -E '^[0-9]+-\s*$' | head -n 400
  done
done
for h in $(grep -rl -i -E 'UIHinge|Hinge' "$SDK/System/Library/Frameworks/UIKit.framework/Headers" 2>/dev/null | head -n 5); do
  echo "=== $h"; grep -n -i -E -B2 -A2 'hinge' "$h" | head -n 120
done
