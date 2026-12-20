#!/usr/bin/env bash
set -euo pipefail

cd "$(dirname "$0")/.."
: "${ANDROID_HOME:?Set ANDROID_HOME to the Android SDK path}"
: "${SCROLL_KEYSTORE_PATH:?Supply the permanent Scroll keystore path}"
: "${SCROLL_KEYSTORE_PASSWORD:?Supply the keystore password in the environment}"
: "${1:?Version name required}" "${2:?Version code required}"

build_tools="$ANDROID_HOME/build-tools/36.0.0"
version_name=$1
version_code=$2
output=${3:-build/scroll-release}
platform=${SCROLL_TARGET_PLATFORM:-android-arm64}
case "$platform" in
  android-arm64) abi=arm64-v8a ;;
  android-x64) abi=x86_64 ;;
  *) exit 2 ;;
esac
[[ "$version_name" =~ ^[0-9]+\.[0-9]+\.[0-9]+(-[a-zA-Z0-9.]+)?$ ]]
[[ "$version_code" =~ ^[1-9][0-9]*$ ]]

export CARGOKIT_RUST_TOOLCHAIN=1.100.1
flutter pub get --enforce-lockfile
flutter build apk --dart-define=UPDATE_SCANNER=mlkit --target-platform "$platform" \
  --build-name "$version_name" --build-number "$version_code"
git diff --exit-code -- pubspec.lock rust/Cargo.lock

mkdir -p "$output"
apk="scroll-$version_name-$abi.apk"
cp build/app/outputs/flutter-apk/app-release.apk "$output/$apk"
(
  cd "$output"
  "$build_tools/apksigner" verify --verbose --print-certs "$apk" > certificate.txt
  "$build_tools/zipalign" -c -v -P 16 4 "$apk" > alignment.txt
  "$build_tools/aapt" dump badging "$apk" > package.txt
  grep -F "package: name='io.github.luxhypnomaster.scroll' versionCode='$version_code' versionName='$version_name'" package.txt
  grep -E "^native-code: '$abi'[[:space:]]*$" package.txt
  expected=$(cat "$OLDPWD/docs/signing-certificate.sha256")
  actual=$(awk -F ': ' '/Signer #1 certificate SHA-256 digest:/ {print $2}' certificate.txt)
  [[ "$actual" == "$expected" ]]
  sha256sum "$apk" > SHA256SUMS
  git -C "$OLDPWD" rev-parse HEAD > source-commit.txt
)
