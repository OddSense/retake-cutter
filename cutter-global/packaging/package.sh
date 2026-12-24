#!/bin/zsh
# Makes the downloads for every system, on a Mac: packaging/package.sh out-folder [windows linux mac-intel mac-apple]
#
# Each one has the app, FFmpeg's libraries for that system, and a small Java of its own, so nothing else has to be installed.
# They get started by the same little launchers that Java's own packaging tool uses.
set -eu
here="$(cd "$(dirname "$0")/.." && pwd)"; mkdir -p "$1"; out="$(cd "$1" && pwd)"; shift
systems=("$@"); (( $# )) || systems=(windows linux mac-intel mac-apple)
name="Retake Cutter"; cache=~/Library/Caches/retake-cutter
version=$(sed -n 's/^app_version=//p' "$here/gradle.properties")
tools=$cache/jdk/mac-aarch64/Contents/Home
# Everything gets made in here, and only the finished downloads are moved out. macOS clears it by itself.
work=$(mktemp -d -t retake-cutter)

if [[ ! -x $tools/bin/jlink ]]; then echo "Get the Java kits first: packaging/kits.sh"; exit 1; fi
python3 "$here/packaging/icon.py" "$work/icons" "$here/src/main/resources/com/studiobing/retake/cutter"
(cd "$here" && JAVA_HOME=$tools ./gradlew gather -q)
mine=("$here"/build/gathered/app/retake-cutter-*.jar)
[[ ${#mine} == 1 && $mine == */retake-cutter-$version.jar ]] || { echo "Not only version $version got gathered: $mine"; exit 1; }

settings() { # app folder
    print "[Application]"
    for jar in "$1"/*.jar; do print "app.classpath=\$APPDIR/$(basename "$jar")"; done
    print "app.mainclass=com.studiobing.retake.cutter.Main\n\n[JavaOptions]"
    # The libraries lie unpacked next to the app, so nothing gets unpacked into the user's folder on the first start.
    print "java-options=-Dorg.bytedeco.javacpp.pathsfirst=true\njava-options=-Djava.library.path=\$APPDIR/native"
    print "java-options=-XX:MaxRAMPercentage=50\njava-options=--enable-native-access=ALL-UNNAMED"
}

pack() {
    local kind=$1 jdk natives root app runtime file
    case $kind in
        windows) jdk=$cache/jdk/windows-x64; natives=windows-x86_64; root="$work/$kind/$name"; app="$root/app"; runtime="$root/runtime" ;;
        linux) jdk=$cache/jdk/linux-x64; natives=linux-x86_64; root="$work/$kind/$name"; app="$root/lib/app"; runtime="$root/lib/runtime" ;;
        mac-intel) jdk=$cache/jdk/mac-x64/Contents/Home; natives=macosx-x86_64 ;;
        mac-apple) jdk=$cache/jdk/mac-aarch64/Contents/Home; natives=macosx-arm64 ;;
        *) echo "No such system: $kind"; return 1 ;;
    esac
    if [[ $kind == mac-* ]]; then root="$work/$kind/$name.app"; app="$root/Contents/app"; runtime="$root/Contents/runtime/Contents/Home"; fi
    mkdir -p "$app/native" "$(dirname "$runtime")"
    for jar in "$here"/build/gathered/app/*.jar; do [[ $jar == *error_prone* ]] || cp "$jar" "$app/"; done
    # Only the libraries themselves. The jars also have what's needed to build other programs with them.
    for jar in "$here"/build/gathered/$natives/*.jar; do
        unzip -q -o -j "$jar" "org/bytedeco/*/$natives*/*.dll" "org/bytedeco/*/$natives*/*.so*" "org/bytedeco/*/$natives*/*.dylib" -d "$app/native" 2>/dev/null || true
    done
    local found=("$app"/native/*jniavcodec*(N)); (( $#found )) || { echo "FFmpeg is missing for $kind"; return 1; }
    settings "$app" > "$app/$name.cfg"
    cp -R "$here/packaging/licenses" "$app/licenses"
    $tools/bin/jlink --module-path "$jdk/jmods" --add-modules java.base,java.desktop,java.logging,java.prefs,jdk.unsupported \
        --strip-java-debug-attributes --no-header-files --no-man-pages --compress zip-6 --output "$runtime"
    local parts="$work/$kind-parts"; mkdir -p "$parts"
    unzip -q -o -j "$jdk/jmods/jdk.jpackage.jmod" 'classes/jdk/jpackage/internal/resources/*jpackageapplauncher*' -d "$parts" 2>/dev/null || true
    case $kind in
        windows)
            file="$name $version (Windows).zip"
            python3 "$here/packaging/exe.py" "$parts/jpackageapplauncherw.exe" "$root/$name.exe" "$work/icons/icon.ico" "$name" $version
            (cd "$work/$kind" && zip -q -r -X "$work/$file" "$name") ;;
        linux)
            file="$name $version (Linux).tar.gz"
            mkdir -p "$root/bin"
            cp "$parts/jpackageapplauncher" "$root/bin/$name"; cp "$parts/libjpackageapplauncheraux.so" "$root/lib/libapplauncher.so"
            cp "$work/icons/icon.png" "$root/lib/$name.png"; cp "$here/packaging/linux-start.sh" "$root/$name"
            chmod 755 "$root/bin/$name" "$root/$name"
            COPYFILE_DISABLE=1 tar -C "$work/$kind" --uid 0 --gid 0 --no-xattrs -czf "$work/$file" "$name" ;;
        mac-*)
            file="$name $version ($([[ $kind == mac-intel ]] && print "Mac Intel" || print "Mac Apple Silicon")).zip"
            mkdir -p "$root/Contents/MacOS" "$root/Contents/Resources" "$root/Contents/runtime/Contents/MacOS"
            cp "$parts/jpackageapplauncher" "$root/Contents/MacOS/$name"; chmod 755 "$root/Contents/MacOS/$name"
            cp "$work/icons/icon.icns" "$root/Contents/Resources/icon.icns"
            cp "$runtime/lib/libjli.dylib" "$root/Contents/runtime/Contents/MacOS/libjli.dylib"
            sed "s/VERSION/$version/g" "$here/packaging/mac-info.plist" > "$root/Contents/Info.plist"
            sed "s/VERSION/$version/g" "$here/packaging/mac-runtime.plist" > "$root/Contents/runtime/Contents/Info.plist"
            find "$root" -type f \( -name '*.dylib' -o -perm +111 \) -print0 | xargs -0 -n 20 codesign --force --sign - 2>/dev/null
            codesign --force --sign - "$root/Contents/runtime" 2>/dev/null; codesign --force --sign - "$root" 2>/dev/null
            codesign --verify --deep --strict "$root"
            ditto -c -k --keepParent "$root" "$work/$file" ;;
    esac
    mv -f "$work/$file" "$out/"
    echo "$file"
}
for kind in $systems; do pack $kind & done; wait
echo "Unpacked in $work"
