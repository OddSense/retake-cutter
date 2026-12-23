#!/bin/sh
# Starts Retake Cutter from wherever this folder is.
# Without a language set, Java can't open files with accents in their names.
[ "$(locale charmap 2>/dev/null)" = "UTF-8" ] || export LC_ALL=C.UTF-8
exec "$(dirname "$(readlink -f "$0")")/bin/Retake Cutter" "$@"
