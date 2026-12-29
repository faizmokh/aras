#!/bin/bash
# Build each channel independently. See Release/README.md for Sparkle setup.
#
#   Release/release.sh archive     archive for the Mac App Store
#   Release/release.sh app-store   export the package for App Store Connect
#   Release/release.sh archive-direct   archive for GitHub Releases
#   Release/release.sh direct      export, notarize and zip the free download
#   Release/release.sh appcast    retry feed signing for the current export
#   Release/release.sh publish-cask   publish to faizmokh/homebrew-tap
#   Release/release.sh check APP   check what an exported app is signed with
#
# Nothing is uploaded to App Store Connect. `direct` sends the app to Apple's
# notary service.
#
# With --register, Xcode may also create what is missing in the developer
# account: this Mac as a device, the App ID, the iCloud container, certificates
# and profiles. An iCloud container can never be deleted or renamed.
set -euo pipefail
cd "$(dirname "$0")/.."

out=.build/release
packages=$PWD/.build/SourcePackages
sparkle=$packages/artifacts/sparkle/Sparkle/bin
account=com.faizmokh.aras
releases=https://github.com/faizmokh/aras/releases
archive=$out/Aras-AppStore.xcarchive
scheme=Aras
channel=AppStore
container=iCloud.com.faizmokh.aras
team=96ZJY6AYCD
# Made once with: xcrun notarytool store-credentials aras-notary
notary_profile=${NOTARY_PROFILE:-aras-notary}

fail() { echo "error: $*" >&2; exit 1; }

command=${1:-}
[ $# -gt 0 ] && shift
register=()
app_argument=
for argument in "$@"; do
    case $argument in
        --register) register=(-allowProvisioningUpdates -allowProvisioningDeviceRegistration) ;;
        *) app_argument=$argument ;;
    esac
done

if [[ $command == archive-direct || $command == direct ]]; then
    archive=$out/Aras-Direct.xcarchive
    channel=Direct
    scheme=ArasDirect
fi

prepare_sparkle() {
    xcodebuild -resolvePackageDependencies -project Aras.xcodeproj -scheme ArasDirect \
        -clonedSourcePackagesDirPath "$packages"
    public_key=$(plutil -extract SUPublicEDKey raw Release/Direct-Info.plist)
    local signing_key
    signing_key=$("$sparkle/generate_keys" --account "$account" -p) ||
        fail "restore the Aras Sparkle signing key in Keychain"
    [ "$signing_key" = "$public_key" ] || fail "Aras Keychain key does not match Direct-Info.plist"
}

check_channel() {
    local app=$1 channel=$2 info=$1/Contents/Info.plist
    local framework=$app/Contents/Frameworks/Sparkle.framework
    if [[ $channel == Direct ]]; then
        [ -f "$framework/Sparkle" ] || fail "missing Sparkle framework"
        [ "$(plutil -extract SUFeedURL raw "$info")" = "$releases/latest/download/appcast.xml" ] ||
            fail "unexpected GitHub feed URL"
        [ "$(plutil -extract SUPublicEDKey raw "$info")" = "$public_key" ] ||
            fail "Sparkle key does not match this Mac’s Aras signing key"
        for service in InstallerLauncher Downloader; do
            [ "$(plutil -extract "SUEnable${service}Service" raw "$info")" = true ] ||
                fail "Sparkle $service service disabled"
        done
    elif [ -e "$framework" ] || plutil -p "$info" | grep -E '"SU(Feed|Public|Enable)' >/dev/null; then
        fail "App Store build contains Sparkle"
    fi
}

generate_feed() {
    local build=$1 zip=$2 updates url signed
    local tag=build-$build
    updates=$(dirname "$zip")
    [ -f "$zip" ] || fail "missing $zip"
    "$sparkle/generate_appcast" --account "$account" --maximum-deltas 0 \
        --download-url-prefix "$releases/download/$tag/" "$updates"
    url=$releases/download/$tag/${zip##*/}
    signed=$(xmllint --xpath "boolean(//enclosure[@url='$url' and @*[local-name()='edSignature' and string-length(.) > 0]])" "$updates/appcast.xml")
    [ "$signed" = true ] || fail "missing signed enclosure for $zip"
    Release/cask.sh "$zip" > "$updates/aras.rb"
    echo "Attach $zip and $updates/appcast.xml to GitHub release $tag and mark it latest."
    echo "After publishing the release, run Release/release.sh publish-cask"
}

publish_cask() {
    local tap=repos/faizmokh/homebrew-tap/contents/Casks
    local tag build zip digest remote_digest sha
    tag=$(gh api repos/faizmokh/aras/releases/latest --jq .tag_name)
    [[ $tag =~ ^build-[0-9]+$ ]] || fail "unexpected latest release tag: $tag"
    build=${tag#build-}
    zip=$out/updates/$tag/Aras-$build.zip
    [ -f "$zip" ] || fail "missing local ZIP for $tag"
    digest=$(shasum -a 256 "$zip" | awk '{print $1}')
    remote_digest=$(gh api "repos/faizmokh/aras/releases/tags/$tag" \
        --jq ".assets[] | select(.name == \"Aras-$build.zip\") | .digest")
    [ "$remote_digest" = "sha256:$digest" ] || fail "missing or mismatched GitHub ZIP digest"
    Release/cask.sh "$zip" > "$out/updates/$tag/aras.rb"
    sha=$(gh api "$tap" --jq '.[] | select(.name == "aras.rb") | .sha')
    local args=()
    if [ -n "$sha" ]; then args+=(-f "sha=$sha"); fi
    gh api --method PUT "$tap/aras.rb" -f "message=Update Aras to $tag" \
        -f "content=$(base64 < "$out/updates/$tag/aras.rb" | tr -d '\n')" \
        ${args[@]+"${args[@]}"} --jq .commit.html_url
}

export_archive() {
    [ -d "$archive" ] || fail "missing $archive. Archive this channel first"
    rm -rf "${out:?}/$1"
    xcodebuild -exportArchive -archivePath "$archive" -exportPath "$out/$1" \
        -exportOptionsPlist "Release/$1.plist" ${register[@]+"${register[@]}"}
}

# Both builds must use the same container, in Production, or they will not see
# each other's data.
check() {
    local app=$1 plist value problems=0
    [ -d "$app" ] || fail "there is no app at $app"
    codesign --verify --deep --strict "$app" || fail "the signature is not valid"
    plist=$(mktemp)
    codesign -d --entitlements - --xml "$app" > "$plist" 2>/dev/null

    expect() {
        value=$(/usr/libexec/PlistBuddy -c "Print :$1" "$plist" 2>/dev/null || true)
        if [ "$value" = "$2" ]; then
            echo "ok       $1 = $value"
        else
            echo "WRONG    $1 = ${value:-missing}, not $2"
            problems=1
        fi
    }
    expect com.apple.developer.icloud-container-identifiers:0 "$container"
    expect com.apple.developer.icloud-services:0 CloudKit
    expect com.apple.developer.icloud-container-environment Production
    expect com.apple.developer.aps-environment production
    expect com.apple.developer.team-identifier "$team"
    expect com.apple.security.app-sandbox true
    if [[ -n ${2:-} ]]; then
        check_channel "$app" "$2"
        local lookup=com.apple.security.temporary-exception.mach-lookup.global-name
        if [[ $2 == Direct ]]; then
            expect "$lookup:0" "$account-spks"
            expect "$lookup:1" "$account-spki"
        elif /usr/libexec/PlistBuddy -c "Print :$lookup" "$plist" >/dev/null 2>&1; then
            fail "unexpected Mach lookup exceptions in App Store build"
        fi
    fi
    if [ -f "$app/Contents/embedded.provisionprofile" ]; then
        echo "ok       provisioning profile"
    else
        echo "WRONG    provisioning profile is missing"
        problems=1
    fi
    rm -f "$plist"
    codesign -dvv "$app" 2>&1 | grep -m1 '^Authority' || true
    [ "$problems" = 0 ] || fail "this build would not sync with the other one"
}

case $command in
    archive|archive-direct)
        settings=(-clonedSourcePackagesDirPath "$packages")
        if [[ $command == archive-direct ]]; then
            prepare_sparkle
        fi
        if [ ${#register[@]} -gt 0 ]; then
            # Xcode registers a device only when it builds for that device.
            xcodebuild build -project Aras.xcodeproj -scheme "$scheme" -configuration Release "${settings[@]}" \
                -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$out/register" "${register[@]}"
        fi
        xcodebuild archive -project Aras.xcodeproj -scheme "$scheme" -configuration Release "${settings[@]}" \
            -destination 'generic/platform=macOS' -archivePath "$archive" ${register[@]+"${register[@]}"}
        check_channel "$archive/Products/Applications/Aras.app" "$channel"
        ;;
    app-store)
        export_archive AppStore
        # The app is inside an installer package.
        package=$(find "$out/AppStore" -name '*.pkg' | head -1)
        [ -n "$package" ] || fail "the export made no package"
        rm -rf "$out/AppStore/expanded"
        pkgutil --expand-full "$package" "$out/AppStore/expanded"
        check "$(find "$out/AppStore/expanded" -name Aras.app -type d | head -1)" AppStore
        echo "Ready to upload: $package"
        ;;
    direct)
        prepare_sparkle
        check_channel "$archive/Products/Applications/Aras.app" Direct
        export_archive Direct
        app=$out/Direct/Aras.app
        check "$app" Direct
        info=$app/Contents/Info.plist
        build=$(plutil -extract CFBundleVersion raw "$info")
        updates=$out/updates/build-$build
        mkdir -p "$updates"
        zip=$updates/Aras-$build.zip
        [ ! -e "$zip" ] || fail "$zip already exists. Increment CURRENT_PROJECT_VERSION."
        ditto -c -k --keepParent "$app" "$out/Direct/upload.zip"
        xcrun notarytool submit "$out/Direct/upload.zip" --keychain-profile "$notary_profile" --wait
        # Fails if Apple turned the app down.
        xcrun stapler staple "$app"
        spctl --assess --type execute --verbose "$app"
        rm "$out/Direct/upload.zip"
        ditto -c -k --keepParent "$app" "$out/Direct/Aras.zip"
        cp "$out/Direct/Aras.zip" "$zip"
        generate_feed "$build" "$zip"
        ;;
    appcast)
        prepare_sparkle
        app=$out/Direct/Aras.app
        check "$app" Direct
        info=$app/Contents/Info.plist
        build=$(plutil -extract CFBundleVersion raw "$info")
        generate_feed "$build" "$out/updates/build-$build/Aras-$build.zip"
        ;;
    publish-cask)
        publish_cask
        ;;
    check)
        check "${app_argument:?give the path of an app}"
        ;;
    *)
        sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac
