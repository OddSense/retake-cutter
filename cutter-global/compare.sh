#!/bin/zsh
# Checks this version against the recordings the Mac app was tested with. First make those: ../cutter/Tests/test.sh footage work < list
#   ./compare.sh footage.mp4 work
here="$(cd "$(dirname "$0")" && pwd)"; footage="$1"; work="$2"
export JAVA_HOME="${JAVA_HOME:-$(/usr/libexec/java_home -v 21)}"
"$here/gradlew" -p "$here" -q runPath checks || exit 1
for t in "$work"/t/*(/); do
    rm -f "$t/out.mov"
    "$JAVA_HOME/bin/java" -cp "$(cat "$here/build/run.path")" com.studiobing.retake.cutter.Main --cut "$t/recording.mov" --notes "$t/notes" --output "$t/out.mov" > "$t/result.json"
    "$work/cuts" "$t"; "$work/verify" "$footage" "$t"
done
