#!/bin/zsh
# Build and validate universal signed app/ZIP/DMG packages without publishing.
set -euo pipefail
project_root="${0:A:h}"
release_dir="${1:-$project_root/build/releases}"
(( $# <= 1 )) || { print -u2 "Usage: $0 [/path/to/release-directory]"; exit 2; }
python3 "$project_root/Tools/release_metadata.py"
if [[ "${WAKECUP_REQUIRE_RELEASE_SIGNING:-0}" == 1 && "${WAKECUP_SIGNING_IDENTITY:--}" == - ]]; then
  print -u2 'Release signing is required; configure WAKECUP_SIGNING_IDENTITY'; exit 2
fi
# Release files must be usable after copying the app to /Applications.
# The signing wrapper retains its private umask for key material.
umask 022
release_dir="${release_dir:a}"
mkdir -p "$release_dir"
stage=$(/usr/bin/mktemp -d "$release_dir/.Wakecup-release-stage-XXXXXXXX")
dmg_mount=''
cleanup() {
  if [[ -n "$dmg_mount" ]] && ! /usr/bin/hdiutil detach -quiet "$dmg_mount" &&
     ! /usr/bin/hdiutil detach -quiet -force "$dmg_mount"; then
    print -u2 "Could not detach the staging volume at $dmg_mount"
    return
  fi
  /bin/rm -rf "$stage"
}
trap cleanup EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
version=$(/usr/bin/plutil -extract CFBundleShortVersionString raw -o - "$project_root/Info.plist")
build=$(/usr/bin/plutil -extract CFBundleVersion raw -o - "$project_root/Info.plist")
stem="Wakecup-$version-universal"
"$project_root/build.sh" --arch universal --output "$stage/Wakecup.app"
/usr/bin/ditto -c -k --sequesterRsrc --keepParent "$stage/Wakecup.app" "$stage/$stem.zip"
/usr/bin/ditto -x -k "$stage/$stem.zip" "$stage/check"
"$project_root/Tests/BuildMetadataTests.sh" "$stage/check/Wakecup.app" universal
for executable in Contents/MacOS/Wakecup Contents/Resources/Helper/local.wakecup.helper; do
  permissions=$(/usr/bin/stat -f %OLp "$stage/check/Wakecup.app/$executable")
  (( (8#$permissions & 8#555) == 8#555 )) || {
    print -u2 "Release executable must be readable and executable by all users: $executable"
    exit 1
  }
done
# Keep the layout volume intact so Finder's background alias resolves to its arrow artwork.
layout="$project_root/Design/Distribution/FinderLayout.dmg"
writable_image="$stage/layout-rw.dmg"
/usr/bin/hdiutil convert -quiet "$layout" -format UDRW -o "$writable_image"
app_kib=$(/usr/bin/du -sk "$stage/Wakecup.app" | /usr/bin/cut -f1)
required_kib=$((app_kib + 16384))
/usr/bin/hdiutil resize -quiet -size "${required_kib}k" "$writable_image"
mkdir "$stage/dmg"
/usr/bin/hdiutil attach -quiet -nobrowse -noautoopen -owners off -mountpoint "$stage/dmg" "$writable_image"
dmg_mount="$stage/dmg"
/usr/bin/ditto "$stage/Wakecup.app" "$stage/dmg/Wakecup.app"
/bin/ln -s /Applications "$stage/dmg/Applications"
/bin/ln -s /Applications/Wakecup.app "$stage/dmg/Open Wakecup"
/bin/cp "$project_root/Design/Distribution/Installation.html" "$stage/dmg/Installation — Установка.html"
# The template carries the link's Finder icon in its resource fork.
if ! /usr/bin/cmp -s "$project_root/Design/Distribution/Security Settings.inetloc" "$stage/dmg/Open Security.inetloc"; then
  print -u2 'Regenerate FinderLayout.dmg after changing the Security shortcut'
  exit 1
fi
# A writable packaging volume can accumulate macOS file-system event logs.
/bin/rm -rf "$dmg_mount/.fseventsd"
/usr/bin/hdiutil detach -quiet "$dmg_mount"
dmg_mount=''
/usr/bin/hdiutil convert -quiet "$writable_image" -format UDZO -o "$stage/$stem.dmg"
/usr/bin/hdiutil verify -quiet "$stage/$stem.dmg"
/usr/bin/hdiutil attach -quiet -readonly -nobrowse -noautoopen -mountpoint "$stage/dmg" "$stage/$stem.dmg"
dmg_mount="$stage/dmg"
python3 "$project_root/Design/Distribution/generate_finder_layout.py" --verify-mounted "$dmg_mount"
/usr/bin/hdiutil detach -quiet "$dmg_mount"
dmg_mount=''

# Promote only after both architectures and both packages passed verification.
release=$(/usr/bin/mktemp -d "$release_dir/Wakecup-$version-$build-XXXXXXXX")
/bin/mv "$stage/Wakecup.app" "$stage/$stem.zip" "$stage/$stem.dmg" "$release/"
(cd "$release"; /usr/bin/shasum -a 256 *.zip *.dmg > SHA256SUMS.txt)
if [[ -n "${WAKECUP_UPDATE_SIGNING_KEY:-}" ]]; then
  python3 "$project_root/Tools/sign_update_manifest.py" "$release" "$WAKECUP_UPDATE_SIGNING_KEY"
fi
print -r -- "Prepared local release artifacts: $release"
if [[ -n "${GITHUB_OUTPUT:-}" ]]; then
  print -r -- "directory=$release" >> "$GITHUB_OUTPUT"
fi
