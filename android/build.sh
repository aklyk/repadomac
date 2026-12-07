#!/bin/bash
set -euo pipefail

root="$(cd "$(dirname "$0")/.." && pwd)"
sdk="${1:-${ANDROID_SDK_ROOT:-$HOME/Library/Android/sdk}}"
tools="$sdk/build-tools/34.0.0"
platform="$sdk/platforms/android-28/android.jar"
output="$root/build/android"
if [[ ! -x "$tools/aapt2" || ! -f "$platform" ]]; then
    echo "Install Android SDK Platform 28 and Build Tools 34.0.0, or pass their SDK directory." >&2
    exit 1
fi
javac_bin="${JAVAC:-javac}"
if [[ -z "${JAVAC:-}" && -x /usr/libexec/java_home ]]; then
    jdk8="$(/usr/libexec/java_home -F -v 1.8 2>/dev/null || true)"
    if [[ -n "$jdk8" ]]; then javac_bin="$jdk8/bin/javac"; fi
fi

mkdir -p "$output"
stage="$(mktemp -d)"
trap 'rm -rf "$stage"' EXIT
mkdir -p "$stage/classes" "$stage/dex" "$stage/res/drawable-nodpi" "$stage/generated"
cp "$root/assets/repadomac/Icon-72@2x.png" "$stage/res/drawable-nodpi/repadomac.png"
"$tools/aapt2" compile --dir "$stage/res" -o "$stage/resources.zip"
"$tools/aapt2" link -I "$platform" --manifest "$root/android/AndroidManifest.xml" \
    --java "$stage/generated" -o "$stage/unsigned.apk" "$stage/resources.zip"

"$javac_bin" -source 8 -target 8 -classpath "$platform" -d "$stage/classes" \
    "$stage/generated/com/aklyk/repadomac/android/R.java" \
    "$root"/android/src/com/aklyk/repadomac/android/*.java
jar cf "$stage/classes.jar" -C "$stage/classes" .
"$tools/d8" --min-api 26 --lib "$platform" --output "$stage/dex" "$stage/classes.jar"
zip -qj "$stage/unsigned.apk" "$stage/dex/classes.dex"
"$tools/zipalign" -f 4 "$stage/unsigned.apk" "$stage/aligned.apk"

key="$output/debug.keystore"
if [[ ! -f "$key" ]]; then
    keytool -genkeypair -keystore "$key" -storepass android -keypass android \
        -alias androiddebugkey -keyalg RSA -keysize 2048 -validity 3650 -dname "CN=RePadoMac Debug"
fi
"$tools/apksigner" sign --ks "$key" --ks-pass pass:android --key-pass pass:android \
    --out "$output/RePadoMac-Android.apk" "$stage/aligned.apk"
"$tools/apksigner" verify "$output/RePadoMac-Android.apk"
printf '%s\n' "$output/RePadoMac-Android.apk"
