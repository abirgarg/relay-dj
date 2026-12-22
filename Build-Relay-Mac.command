#!/bin/bash
set -euo pipefail
cd "$(dirname "$0")"
if [ "$(uname -s)" != Darwin ]; then echo "Build Relay Decks 0.4.3 on macOS 14 or later."; exit 1; fi
if ! xcrun --find swiftc >/dev/null 2>&1; then echo "Install Apple's Xcode Command Line Tools first with xcode-select --install."; exit 1; fi
output="${RELAY_BUILD_DIR:-$PWD}"
mkdir -p "$output"
output="$(cd "$output" && pwd -P)"
destination="$output/Relay Decks 0.4.3.app"
option="${1:-open}"
previous_signed=0
stamp="$(shasum -a 256 Mac/*.swift Mac/Aspects/*.swift Mac/*.js Mac/techniques/*.js Mac/Info.plist Mac/Relay.png Build-Relay-Mac.command | shasum -a 256 | awk '{ print $1 }')"
if [ -e "$destination" ]; then
    # Read the signature first, then match. With pipefail, grep -q can close the
    # pipe early and make a signed app look unsigned, which rebuilt it every time.
    signature="$(codesign -dv "$destination" 2>&1 || true)"
    case "$signature" in *'Signature size='*) previous_signed=1;; esac
    if [ -f "$destination/Contents/Resources/RelaySourceHash" ] && [ "$(cat "$destination/Contents/Resources/RelaySourceHash")" = "$stamp" ] &&
       { [ "$previous_signed" = 1 ] || [ "${RELAY_ADHOC:-0}" = 1 ]; }; then
        codesign --verify --strict "$destination"
        if [ "$option" != "--build-only" ]; then open "$destination"; fi
        exit 0
    fi
    if [ ! -f "$destination/Contents/Resources/RelaySourceHash" ]; then
        echo "An unrelated app exists at $destination. Move it aside first."
        exit 1
    fi
    if [ "$output" = "$PWD" ] && pgrep -x RelayMac >/dev/null 2>&1; then echo "Quit Relay Decks before rebuilding."; exit 1; fi
fi
stage=$(mktemp -d "$output/.relay-build.XXXXXXXX")
trap 'rm -rf "$stage"' EXIT
app="$stage/Relay Decks 0.4.3.app"
mkdir -p "$app/Contents/MacOS" "$app/Contents/Resources"
printf %s "$stamp" > "$app/Contents/Resources/RelaySourceHash"
cp Mac/Info.plist "$app/Contents/"
cp Mac/Planner.js "$app/Contents/Resources/"
mkdir -p "$app/Contents/Resources/techniques"
cp Mac/techniques/*.js "$app/Contents/Resources/techniques/"
plutil -lint "$app/Contents/Info.plist"
echo "Building Relay Decks 0.4.3…"
xcrun --sdk macosx swiftc -O -parse-as-library -swift-version 5 \
    -module-cache-path "${CLANG_MODULE_CACHE_PATH:-$stage/modules}" \
    -target "$(uname -m)-apple-macosx14.0" \
    Mac/*.swift Mac/Aspects/*.swift -o "$app/Contents/MacOS/RelayMac"
# Modern ICNS entries contain PNG data. Package them without requiring a GUI session.
for size in 16 32 64 128 256 512; do
    sips -z "$size" "$size" Mac/Relay.png --out "$stage/$size.png" >/dev/null
done
/usr/bin/python3 - "$stage" "$app/Contents/Resources/Relay.icns" <<'ICON'
from pathlib import Path
from struct import pack
import sys

folder, output = map(Path, sys.argv[1:])
def chunk(tag, data):
    return pack(">4sI", tag, len(data) + 8) + data

sizes = [(b"icp4", 16), (b"icp5", 32), (b"icp6", 64), (b"ic07", 128),
         (b"ic08", 256), (b"ic09", 512), (b"ic11", 32), (b"ic12", 64),
         (b"ic13", 256), (b"ic14", 512)]
images = [chunk(tag, (folder / f"{size}.png").read_bytes()) for tag, size in sizes]
images.append(chunk(b"ic10", Path("Mac/Relay.png").read_bytes()))
output.write_bytes(chunk(b"icns", b"".join(images)))
ICON
# A stable local identity keeps the macOS Accessibility grant valid across
# rebuilds. An ad-hoc signature is tied to one binary hash, so every rebuild
# would silently revoke deck access. The identity lives in its own keychain
# outside this folder and never touches the login keychain or trust settings.
signing="$HOME/Library/Application Support/Relay Decks/Signing"
keychain="$signing/relay-signing.keychain-db"
make_identity() {
    mkdir -p "$signing" && chmod 700 "$signing"
    local work password p12
    work="$(mktemp -d)"
    password="$(uuidgen)"; p12="$(uuidgen)"
    cat > "$work/cert.cnf" <<'CNF'
[req]
distinguished_name=dn
x509_extensions=ext
prompt=no
[dn]
CN=Relay Decks Local Signing
[ext]
basicConstraints=critical,CA:false
keyUsage=critical,digitalSignature
extendedKeyUsage=critical,codeSigning
subjectKeyIdentifier=hash
CNF
    openssl req -x509 -newkey rsa:2048 -sha256 -days 3650 -nodes -config "$work/cert.cnf" \
        -keyout "$work/key.pem" -out "$work/cert.pem" 2>/dev/null &&
    openssl pkcs12 -export -inkey "$work/key.pem" -in "$work/cert.pem" -name "Relay Decks Local Signing" \
        -out "$work/id.p12" -passout "pass:$p12" &&
    security create-keychain -p "$password" "$keychain" &&
    security set-keychain-settings "$keychain" &&
    security unlock-keychain -p "$password" "$keychain" &&
    security import "$work/id.p12" -k "$keychain" -P "$p12" -T /usr/bin/codesign >/dev/null &&
    security set-key-partition-list -S apple-tool:,apple:,codesign: -s -k "$password" "$keychain" >/dev/null &&
    printf %s "$password" > "$signing/keychain-password" && chmod 600 "$signing/keychain-password"
    local status=$?
    rm -rf "$work"
    return $status
}
signed=0
if [ "${RELAY_ADHOC:-0}" != 1 ]; then
    if [ ! -f "$keychain" ]; then make_identity || echo "Could not create the local signing identity."; fi
    if [ -f "$keychain" ] && [ -f "$signing/keychain-password" ] &&
       security unlock-keychain -p "$(cat "$signing/keychain-password")" "$keychain" 2>/dev/null; then
        identity="$(security find-identity -p codesigning "$keychain" | awk '/"Relay Decks Local Signing"/ { print $2; exit }')"
        if [ -n "$identity" ] && codesign --force --sign "$identity" --keychain "$keychain" "$app"; then signed=1; fi
    fi
fi
if [ "$signed" != 1 ]; then
    if [ "$previous_signed" = 1 ]; then
        echo "The local signing identity is unavailable. The signed Relay app has been left in place." >&2
        echo "For an isolated test build, set RELAY_BUILD_DIR to a separate folder and RELAY_ADHOC=1." >&2
        exit 2
    fi
    echo "Using an ad-hoc signature. macOS will ask for deck access again after every rebuild."
    codesign --force --sign - "$app"
fi
codesign --verify --strict "$app"
if [ -e "$destination" ]; then
    backup="$output/Checks/earlier-builds/$(uuidgen)"
    mkdir -p "$backup"
    mv "$destination" "$backup/"
fi
if ! mv "$app" "$destination"; then
    if [ -n "${backup:-}" ] && [ ! -e "$destination" ]; then mv "$backup/Relay Decks 0.4.3.app" "$destination"; fi
    exit 1
fi
echo "Relay Decks 0.4.3 compiled and signed locally."
if [ "$option" != "--build-only" ]; then open "$destination"; fi
