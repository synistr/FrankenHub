#!/usr/bin/env bash
# Build locally on Linux. No device connection or developer account required.
set -euo pipefail
cd "$(dirname "$0")"
umask 022
theos=${THEOS:-"$HOME/theos"}
bin=${THEOS_BIN:-"$theos/toolchain/linux/iphone/bin"}
sdk=${SDKROOT:-"$theos/sdks/iPhoneOS26.5.sdk"}
clang=${CLANG:-"$bin/clang"}
export SOURCE_DATE_EPOCH=${SOURCE_DATE_EPOCH:-1767225600}
if [[ ! -f "$sdk/System/Library/PrivateFrameworks/Preferences.framework/Preferences.tbd" ]]; then
    echo "Set SDKROOT to an iOS SDK with the Preferences framework." >&2
    exit 1
fi

mkdir -p build
work=$(mktemp -d build/stage.XXXXXXXX)
trap 'rm -rf -- "$work"' EXIT
cc -std=c11 -Wall -Wextra -Werror tests/policy.c -o "$work/policy"
"$work/policy"

flags=(-isysroot "$sdk" --ld-path="$bin/ld" -fobjc-arc -Os -Wall -Wextra -Werror
       -Wl,-S,-x -framework Foundation -fdebug-prefix-map="$PWD"=.)
prefs=(-framework UIKit -framework Preferences -F"$sdk/System/Library/PrivateFrameworks"
       -iframework "$sdk/System/Library/SubFrameworks" -idirafter "$theos/vendor/include")

universal() {
    local output=$1 identifier=$2
    shift 2
    "$bin/llvm-lipo" -create "$@" -output "$output"
    "$bin/ldid" -S -I"$identifier" "$output"
    chmod 0755 "$output"
}

package() {
    local arch=$1 prefix=$2 inject=$3 cpu script
    local root="$work/$arch" path="$work/$arch$prefix"
    local bundle="$path/Library/PreferenceBundles/FrankenHubPrefs.bundle"
    local loader="$path/Library/PreferenceLoader/Preferences"
    local doc="$path/usr/share/doc/org.frankenhub.tweak"
    mkdir -p "$root/DEBIAN" "$path$inject" "$bundle" "$loader" "$doc"

    for cpu in arm64 arm64e; do
        local target=(-target "$cpu-apple-ios16.2" "-DFH_PREFIX=\"$prefix\"")
        "$clang" "${target[@]}" "${flags[@]}" -dynamiclib -install_name "$prefix$inject/FrankenHub.dylib" \
            src/FrankenHub.m -o "$work/hub.$cpu"
        "$clang" "${target[@]}" "${flags[@]}" "${prefs[@]}" -bundle \
            prefs/Controller.m -o "$work/prefs.$cpu"
    done
    universal "$path$inject/FrankenHub.dylib" org.frankenhub.tweak "$work"/hub.{arm64,arm64e}
    universal "$bundle/FrankenHubPrefs" org.frankenhub.tweak.prefs "$work"/prefs.{arm64,arm64e}
    install -m 0644 packaging/FrankenHub.plist "$path$inject/"
    install -m 0644 prefs/Info.plist "$bundle/"
    install -m 0644 prefs/FrankenHub.plist "$loader/"
    install -m 0644 LICENSE NOTICE "$doc/"
    sed "s/@ARCH@/$arch/g" packaging/control > "$root/DEBIAN/control"
    for script in postinst postrm; do
        sed "s|@PREFIX@|$prefix|g" "packaging/$script" > "$root/DEBIAN/$script"
        chmod 0755 "$root/DEBIAN/$script"
        sh -n "$root/DEBIAN/$script"
    done
    find "$root" -exec touch -d "@$SOURCE_DATE_EPOCH" {} +
    dpkg-deb --root-owner-group -Zxz --build "$root" "$work/"
}

package iphoneos-arm64 /var/jb /usr/lib/TweakInject
package iphoneos-arm '' /Library/MobileSubstrate/DynamicLibraries
python3 tests/packages.py "$work"/*.deb
mv "$work"/*.deb build/
