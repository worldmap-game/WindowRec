#!/bin/bash
# WindowRec をビルドして build/WindowRec.app を作る。
# UNIVERSAL=1 で arm64 + x86_64 の配布用ビルド、SIGN_ID=- でアドホック署名（CI用）。
#
# 署名：初回にこのMac専用の自己署名証明書「WindowRec Local Signing」をログインキーチェーンに作り、
# 以後はそれで署名する。署名が毎回同じになるので、再ビルドしても画面収録の許可が外れない。
# 証明書を作れなかった場合はアドホック署名にフォールバックする（その場合は再ビルドのたびに許可し直し）。
set -euo pipefail
cd "$(dirname "$0")"

APP="build/WindowRec.app"
IDENTITY="WindowRec Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

VERSION="$(tr -d '[:space:]' < ../VERSION 2>/dev/null || true)"
VERSION="${VERSION:-0.0.0}"

rm -rf "$APP"
mkdir -p "$APP/Contents/MacOS" "$APP/Contents/Resources"

compile() { # arch output
  swiftc -O -parse-as-library -swift-version 5 \
    -target "$1-apple-macos13.0" \
    Sources/*.swift \
    -o "$2"
}

if [ "${UNIVERSAL:-0}" = 1 ]; then
  # 配布用：arm64 + x86_64
  compile arm64 build/WindowRec-arm64
  compile x86_64 build/WindowRec-x86_64
  lipo -create -output "$APP/Contents/MacOS/WindowRec" build/WindowRec-arm64 build/WindowRec-x86_64
  rm -f build/WindowRec-arm64 build/WindowRec-x86_64
else
  compile "$(uname -m)" "$APP/Contents/MacOS/WindowRec"
fi

cp Info.plist "$APP/Contents/Info.plist"
/usr/libexec/PlistBuddy -c "Set :CFBundleShortVersionString $VERSION" \
  -c "Set :CFBundleVersion $VERSION" "$APP/Contents/Info.plist"
# アプリ内アップデートで使うインストーラ
cp ../install.sh "$APP/Contents/Resources/install.sh"

make_identity() {
  local tmp
  tmp="$(mktemp -d)"
  cat > "$tmp/cfg" <<CFG
[req]
distinguished_name = dn
x509_extensions = ext
prompt = no
[dn]
CN = $IDENTITY
[ext]
basicConstraints = critical,CA:false
keyUsage = critical,digitalSignature
extendedKeyUsage = critical,codeSigning
CFG
  /usr/bin/openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cfg" >/dev/null 2>&1
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -name "$IDENTITY" -out "$tmp/id.p12" -passout pass:windowrec >/dev/null 2>&1
  security import "$tmp/id.p12" -k "$KEYCHAIN" -P windowrec -T /usr/bin/codesign >/dev/null
  rm -rf "$tmp"
}

SIGN="${SIGN_ID:-}"
if [ -z "$SIGN" ]; then
  if ! security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
    echo "署名用の証明書を作成します（初回のみ）"
    make_identity || true
  fi
  SIGN="$IDENTITY"
fi

if codesign --force --sign "$SIGN" "$APP" 2>/dev/null; then
  echo "signed: $SIGN"
else
  echo "署名証明書が使えなかったため、アドホック署名にします"
  codesign --force --sign - "$APP"
fi

echo "built: $(pwd)/$APP"
