#!/bin/sh
# Assembles and signs the app. Called by build.zig:
#   bundle.sh OUT.app VERSION MIN_MACOS IDENTITY EXE INFO_PLIST ICON CREDITS [NAME LICENCE]...
set -eu
app=$1 version=$2 macos=$3 identity=$4 exe=$5 plist=$6 icon=$7 credits=$8
shift 8
contents=$app/Contents
rm -rf "$contents"
mkdir -p "$contents/MacOS" "$contents/Resources/Licenses"
cp "$exe" "$contents/MacOS/fotochema-monochrome"
chmod u+w "$contents/MacOS/fotochema-monochrome"
# The linker signs it too, and codesign would remark on replacing that.
codesign --remove-signature "$contents/MacOS/fotochema-monochrome"
sed -e "s/@VERSION@/$version/" -e "s/@MACOS@/$macos/" "$plist" > "$contents/Info.plist"
plutil -lint -s "$contents/Info.plist"
cp "$icon" "$contents/Resources/AppIcon.icns"
cp "$credits" "$contents/Resources/Credits.html"
while [ $# -gt 1 ]; do
    cat "$2" >> "$contents/Resources/Licenses/$1.txt"
    shift 2
done
chmod -R u+w "$app"
if [ "$identity" = - ]; then
    codesign --force --sign - "$app"
else
    # What notarisation requires.
    codesign --force --options runtime --timestamp --sign "$identity" "$app"
fi
