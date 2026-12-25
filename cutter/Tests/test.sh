#!/bin/zsh
# Makes fake recordings with a known right answer out of real 60 fps footage, cuts them, and checks every frame.
#   Tests/test.sh footage.mp4 work-folder < list      where each line of the list is: name start seconds seed [options]
# Options: tap hold quick still vfr low30 big cam nodate menu dark stall noted clock. See MakeTest.swift.
set -e
here="$(cd "$(dirname "$0")" && pwd)"; footage="$1"; work="$2"; src="$here/../Sources"
mkdir -p "$work/make" && cp "$here/MakeTest.swift" "$work/make/main.swift" && cp "$here/CLI.swift.txt" "$work/main.swift"
flags=(-O -swift-version 5 -enable-bare-slash-regex)
swiftc $flags "$work/make/main.swift" "$here/Shared.swift" -o "$work/mktest" 2>/dev/null &
swiftc $flags "$src"/{Takes,Look,Finder,Joiner,Splicer,Sound,Cutter,Transcript,CommandLine}.swift "$work/main.swift" -o "$work/cut" &
swiftc $flags -parse-as-library "$src"/{Takes,Look,Finder}.swift "$here/Cuts.swift" -o "$work/cuts" &
swiftc $flags -parse-as-library "$src"/{Takes,Look,Finder,Joiner,Splicer,Sound}.swift "$here"/{Shared,Verify}.swift -o "$work/verify" 2>/dev/null &
swiftc $flags -parse-as-library "$src"/{Takes,Look,Finder}.swift "$here/Runs.swift" -o "$work/runs" &
wait
"$work/runs"
while read -r name start seconds seed kinds; do
    t="$work/t/$name"
    "$work/mktest" "$footage" $start $seconds $seed "$t" ${=kinds}
    rm -f "$t/out.mov"
    "$work/cut" --cut "$t/recording.mov" --notes "$t/notes" --output "$t/out.mov" > "$t/result.json" || true
    "$work/cuts" "$t"
    "$work/verify" "$footage" "$t"
done
