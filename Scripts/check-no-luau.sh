#!/bin/sh
# Fails while any tracked file name or line still mentions the scripting stack this fork removed.
set -eu
cd "$(dirname "$0")/.."
pattern='luau|\blua\b|omnishell|omniflex|scripthost|init\.lua|configscript|flexrecipe|shellwidget|shelldefault|shellcore|communitycatalog'
self=Scripts/check-no-luau.sh

names=$(git ls-files --cached --others --exclude-standard | grep -v "^$self\$" | grep -Ei "$pattern" || true)
lines=$(git grep --untracked -I -n -i -E "$pattern" -- ":!$self" || true)

count() { [ -z "$1" ] && echo 0 || printf '%s\n' "$1" | wc -l | tr -d ' '; }
echo "file names: $(count "$names")"
echo "lines: $(count "$lines") in $(printf '%s\n' "$lines" | cut -d: -f1 | sort -u | grep -c . || true) files"

if [ -n "$names$lines" ]; then
    [ "${1:-}" = "-v" ] && { printf '%s\n' "$names"; printf '%s\n' "$lines" | cut -c1-200; }
    exit 1
fi
