#!/bin/bash
# Render a Homebrew cask from the exact archive shipped via Sparkle.
set -euo pipefail
zip=${1:?provide the versioned Aras ZIP}
info=$(unzip -p "$zip" Aras.app/Contents/Info.plist | plutil -convert xml1 -o - -)
field() { plutil -extract "$1" raw - <<< "$info"; }
version=$(field CFBundleShortVersionString)
build=$(field CFBundleVersion)
repo=https://github.com/faizmokh/aras

[[ $(field CFBundleIdentifier) == com.faizmokh.aras &&
   $(field SUFeedURL) == "$repo/releases/latest/download/appcast.xml" &&
   $(field LSMinimumSystemVersion) == 27.0 &&
   $version =~ ^[0-9]+(\.[0-9]+)*$ && $build =~ ^[0-9]+$ &&
   ${zip##*/} == "Aras-$build.zip" ]] || {
    echo "Unexpected Aras release metadata, deployment target or ZIP name" >&2
    exit 1
}
digest=$(shasum -a 256 "$zip" | awk '{print $1}')
cat <<CASK
cask "aras" do
  version "$version,$build"
  sha256 "$digest"

  url "$repo/releases/download/build-#{version.csv.second}/Aras-#{version.csv.second}.zip"
  name "Aras"
  desc "Outliner for notes and tasks"
  homepage "$repo"

  auto_updates true
  depends_on macos: :golden_gate

  app "Aras.app"
end
CASK
