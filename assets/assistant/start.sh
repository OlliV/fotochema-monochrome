#!/bin/sh
# Started by the Claude app: finds Fotochema Monochrome, wherever it is, and
# lets that do the talking.
id=io.github.olliv.fotochema-monochrome
name="Fotochema Monochrome.app"
try() {
    exe="$1/Contents/MacOS/fotochema-monochrome"
    if [ -x "$exe" ]; then exec "$exe" --mcp; fi
}
try "/Applications/$name"
try "$HOME/Applications/$name"
try "$(/usr/bin/mdfind "kMDItemCFBundleIdentifier == '$id'" | /usr/bin/head -n 1)"
echo "Fotochema Monochrome is not on this Mac" >&2
exit 1
