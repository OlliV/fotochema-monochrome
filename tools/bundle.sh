#!/bin/sh
# Assembles and signs the app. ENTITLEMENTS may be empty. Called by build.zig:
#   bundle.sh OUT.app VERSION MIN_MACOS IDENTITY EXE INFO_PLIST ICON CREDITS HELP_PAGES HELP_PLIST MANIFEST START ENTITLEMENTS FILM_LOOKS [NAME LICENCE]...
set -eu
app=$1 version=$2 macos=$3 identity=$4 exe=$5 plist=$6 icon=$7 credits=$8 pages=$9 help_plist=${10}
manifest=${11} start=${12} entitlements=${13} film_looks=${14}
shift 14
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
# The tables of *Film look*, which src/pipeline/color/film_look/stocks.zig reads.
mkdir "$contents/Resources/Film Looks"
cp "$film_looks"/*.cube "$contents/Resources/Film Looks/"
# The help book: the pages tools/help.zig made, and an index for searching them.
help="$contents/Resources/Fotochema Monochrome.help/Contents"
mkdir -p "$help/Resources"
cp -R "$pages" "$help/Resources/en.lproj"
chmod -R u+w "$help"
sed -e "s/@VERSION@/$version/" "$help_plist" > "$help/Info.plist"
plutil -lint -s "$help/Info.plist"
sips -s format png -Z 64 "$icon" --out "$help/Resources/en.lproj/images/icon.png" > /dev/null
hiutil -I corespotlight -Caf "$help/Resources/search.cshelpindex" -s en "$help/Resources/en.lproj"
mv "$help/Resources/search.cshelpindex" "$help/Resources/en.lproj/"
# The extension that sets up the Claude app: a zip that Settings opens with it.
extension=$(mktemp -d)
trap 'rm -rf "$extension"' EXIT
sed -e "s/@VERSION@/$version/" "$manifest" > "$extension/manifest.json"
plutil -convert json -o /dev/null "$extension/manifest.json"
cp "$start" "$extension/start.sh"
sips -s format png -Z 512 "$icon" --out "$extension/icon.png" > /dev/null
(cd "$extension" && zip -q -X extension.mcpb manifest.json start.sh icon.png)
mv "$extension/extension.mcpb" "$contents/Resources/Fotochema Monochrome.mcpb"
while [ $# -gt 1 ]; do
    cat "$2" >> "$contents/Resources/Licenses/$1.txt"
    shift 2
done
chmod -R u+w "$app"
if [ "$identity" = - ]; then
    codesign --force --sign - "$app"
else
    # What notarisation requires.
    codesign --force --options runtime --timestamp ${entitlements:+--entitlements "$entitlements"} --sign "$identity" "$app"
fi
