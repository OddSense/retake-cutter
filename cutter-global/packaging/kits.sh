#!/bin/zsh
# Gets the Java kits the packages are made from, one for each system. About 1 GB, only needed once.
set -eu
cache=~/Library/Caches/retake-cutter/jdk; mkdir -p $cache; cd $cache
curl -sSfL "https://api.adoptium.net/v3/assets/latest/21/hotspot?image_type=jdk" | python3 -I -c "
import json, sys
for a in json.load(sys.stdin):
    b = a['binary']
    if (b['os'], b['architecture']) in [('windows', 'x64'), ('linux', 'x64'), ('mac', 'x64'), ('mac', 'aarch64')]:
        print(b['os'] + '-' + b['architecture'], b['package']['link'], b['package']['checksum'])" > list.txt
while read -r kit link sum; do
    [[ -d $kit ]] && { echo "$kit is there already"; continue; }
    (file=$(basename "$link"); [[ -f $file ]] || curl -sSfL -o "$file" "$link"; echo "$sum  $file" | shasum -a 256 -c -
    mkdir $kit
    if [[ $file == *.zip ]]; then unzip -q "$file" -d $kit; mv $kit/jdk-*/* $kit/; else tar xzf "$file" -C $kit --strip-components 1; fi) &
done < list.txt; wait
