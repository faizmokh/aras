#!/bin/bash
# Makes the two builds of Aras from one archive, so both hold the same code:
#
#   Release/release.sh archive     build and archive the app
#   Release/release.sh app-store   export the package for App Store Connect
#   Release/release.sh direct      export, notarize and zip the free download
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
archive=$out/Aras.xcarchive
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

export_archive() {
    [ -d "$archive" ] || fail "no archive yet. Run: Release/release.sh archive"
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
    archive)
        if [ ${#register[@]} -gt 0 ]; then
            # Xcode registers a device only when it builds for that device.
            xcodebuild build -project Aras.xcodeproj -scheme Aras -configuration Release \
                -destination "platform=macOS,arch=$(uname -m)" -derivedDataPath "$out/register" "${register[@]}"
        fi
        rm -rf "$archive"
        xcodebuild archive -project Aras.xcodeproj -scheme Aras -configuration Release \
            -destination 'generic/platform=macOS' -archivePath "$archive" ${register[@]+"${register[@]}"}
        ;;
    app-store)
        export_archive AppStore
        # The app is inside an installer package.
        package=$(find "$out/AppStore" -name '*.pkg' | head -1)
        [ -n "$package" ] || fail "the export made no package"
        rm -rf "$out/AppStore/expanded"
        pkgutil --expand-full "$package" "$out/AppStore/expanded"
        check "$(find "$out/AppStore/expanded" -name Aras.app -type d | head -1)"
        echo "Ready to upload: $package"
        ;;
    direct)
        export_archive Direct
        app=$out/Direct/Aras.app
        check "$app"
        ditto -c -k --keepParent "$app" "$out/Direct/upload.zip"
        xcrun notarytool submit "$out/Direct/upload.zip" --keychain-profile "$notary_profile" --wait
        # Fails if Apple turned the app down.
        xcrun stapler staple "$app"
        spctl --assess --type execute --verbose "$app"
        rm "$out/Direct/upload.zip"
        ditto -c -k --keepParent "$app" "$out/Direct/Aras.zip"
        echo "Ready to publish: $out/Direct/Aras.zip"
        ;;
    check)
        check "${app_argument:?give the path of an app}"
        ;;
    *)
        sed -n '2,15p' "$0" | sed 's/^# \{0,1\}//'
        exit 1
        ;;
esac
