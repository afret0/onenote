#!/usr/bin/env bash
set -euo pipefail

ver="${1:?usage: tool/build_release.sh <version> [mac apk web ...]}"
cd "$(dirname "$0")/.."
root="$(pwd)"
shift || true
targets=("$@")
if [ ${#targets[@]} -eq 0 ]; then targets=(mac apk web); fi

export PUB_HOSTED_URL=https://pub.flutter-io.cn
export FLUTTER_STORAGE_BASE_URL=https://storage.flutter-io.cn
export GRADLE_OPTS="-Dorg.gradle.daemon=false"
export ANDROID_HOME="${ANDROID_HOME:-$HOME/Library/Android/sdk}"
jdk21="$HOME/Library/Java/JavaVirtualMachines/corretto-21.0.3/Contents/Home"
if [ -d "$jdk21" ]; then export JAVA_HOME="$jdk21"; fi

envfile="${ONENOTE_WEBDAV_ENV:-$HOME/.config/webdav/webdav.env}"
if [ ! -f "$envfile" ]; then
  echo "missing webdav env: $envfile" >&2
  exit 1
fi
vals=()
while IFS= read -r line || [ -n "$line" ]; do
  line="${line//[[:space:]]/}"
  if [ -n "$line" ]; then vals+=("$line"); fi
done < "$envfile"
WD_URL="${vals[0]:-}"
WD_USER="${vals[1]:-}"
WD_PASS="${vals[2]:-}"
base="${WD_URL%/}/onenote"
if [ -z "$WD_URL" ] || [ -z "$WD_USER" ] || [ -z "$WD_PASS" ]; then
  echo "webdav env incomplete (need url/user/pass lines)" >&2
  exit 1
fi

dist="build/dist"
mkdir -p "$dist"

upload() {
  local f="$1" name
  name="$(basename "$f")"
  curl -fsS -m 60 --noproxy '*' -u "$WD_USER:$WD_PASS" -X MKCOL "$base/" || true
  curl -fsS -m 60 --noproxy '*' -u "$WD_USER:$WD_PASS" -X MKCOL "$base/$ver/" || true
  curl -fsS -m 900 --noproxy '*' --speed-time 60 --speed-limit 10240 --retry 2 --retry-all-errors --retry-delay 5 -u "$WD_USER:$WD_PASS" -T "$f" "$base/$ver/$name"
  shasum -a 256 "$f" | awk '{print $1}' > "$f.sha256"
  curl -fsS -m 60 --noproxy '*' -u "$WD_USER:$WD_PASS" -T "$f.sha256" "$base/$ver/$name.sha256"
  echo "uploaded $name + sha256"
}

for t in "${targets[@]}"; do
  case "$t" in
    mac)
      flutter build macos --release
      staging="$dist/dmg-staging"
      rm -rf "$staging"
      mkdir -p "$staging"
      cp -R build/macos/Build/Products/Release/onenote.app "$staging/"
      ln -s /Applications "$staging/Applications"
      hdiutil create -volname "onenote" -srcfolder "$staging" -ov -format UDZO "$dist/onenote_$ver.dmg"
      upload "$dist/onenote_$ver.dmg"
      ;;
    apk)
      if [ ! -f android/key.properties ]; then
        echo "android/key.properties missing: local apk would be debug-signed, refuse" >&2
        exit 1
      fi
      flutter build apk --release --target-platform android-arm64
      cp build/app/outputs/flutter-apk/app-release.apk "$dist/onenote_$ver.apk"
      apksigner="$ANDROID_HOME/build-tools/36.0.0/apksigner"
      if [ -x "$apksigner" ]; then
        cert=$("$apksigner" verify --print-certs "$dist/onenote_$ver.apk" | grep -i 'Signer #1 certificate SHA-256' | awk '{print $NF}')
        if [ "$cert" != "bdcb3d0b3ac5802c543f404c018d3f198607e46271ed32c6128643a71e851464" ]; then
          echo "apk signing cert mismatch: $cert" >&2
          exit 1
        fi
      fi
      upload "$dist/onenote_$ver.apk"
      ;;
    web)
      flutter build web --release
      (cd build/web && zip -qr "$root/$dist/onenote_${ver}_web.zip" .)
      upload "$dist/onenote_${ver}_web.zip"
      ;;
    *)
      echo "unknown target: $t (mac apk web)" >&2
      exit 1
      ;;
  esac
done