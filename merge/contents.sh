#!/bin/bash
# contents.sh APP none|testpage : does a built app hold the Live Photo test page, its clips or the camera reference file?
# Looks at file names, file contents (sha of every file of the removed LiveTest/, kept in livetest.sha) and at words only the test page has, in every binary.
set -uo pipefail
A="$1"; WANT="$2"; bad=0
names=$(find "$A" -name 'test_*' | wc -l | tr -d ' ')
find "$A" -type f -exec shasum -a 256 {} + | cut -d' ' -f1 | LC_ALL=C sort -u > /tmp/a.sha; LC_ALL=C sort -u merge/livetest.sha > /tmp/t.sha
same=$(LC_ALL=C comm -12 /tmp/a.sha /tmp/t.sha | wc -l | tr -d ' ')
words=0; for b in $(find "$A" -type f -perm +111); do for w in 'Live Photo test' 'copies a camera file in full' 'test_camera' 'wall.livelab' 'LiveTestPage' 'FOLDFRAME_LIVETEST'; do
  LC_ALL=C grep -aq "$w" "$b" && { words=$((words+1)); echo "  ${b##*/}: $w"; }; done; done
echo "$A ($(find "$A" -type f | wc -l | tr -d ' ') files): test_* files $names, files equal to one of LiveTest/ $same of $(wc -l < /tmp/t.sha | tr -d ' '), words of the test page $words"
if [ "$WANT" = none ]; then [ "$names$same$words" = 000 ]; else [ "$names" -gt 0 ] && [ "$same" -gt 0 ] && [ "$words" -gt 0 ]; fi && echo "CONTENTS $WANT: PASS" || { echo "CONTENTS $WANT: FAIL"; exit 1; }
