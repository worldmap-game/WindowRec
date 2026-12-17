#!/bin/bash
# WindowRec インストーラ兼アップデータ（macOS / Git・Xcode不要）
#
# 実行例:
#   curl -fsSL https://raw.githubusercontent.com/worldmap-game/WindowRec/main/install.sh | bash
#
# GitHub Releases からビルド済みの WindowRec.app（arm64 + x86_64）を取得して
# ~/Applications に入れ、このMac専用の署名を付けて起動する。
# 署名を毎回同じにすることで、アップデートしても画面収録の許可が外れない。
#
# オプション:
#   --repo <owner/repo>   取得元の GitHub リポジトリ
#   --from-zip <zip>      ローカルの WindowRec-mac.zip から導入
#   --dest <path>         インストール先（既定: ~/Applications/WindowRec.app）
#   --wait-pid <pid>      入れ替えの直前にこのプロセスを終了させる（アプリ内アップデート用）
#   --no-open             完了後に起動しない
set -eo pipefail
export LANG="${LANG:-ja_JP.UTF-8}" LC_CTYPE="${LC_CTYPE:-UTF-8}"
trap '' HUP

REPO="${WINDOWREC_REPO:-worldmap-game/WindowRec}"
DEST="$HOME/Applications/WindowRec.app"
FROM_ZIP=""
WAIT_PID=""
NO_OPEN=0
IDENTITY="WindowRec Local Signing"
KEYCHAIN="$HOME/Library/Keychains/login.keychain-db"

while [ $# -gt 0 ]; do
  case "$1" in
    --repo) REPO="$2"; shift 2 ;;
    --from-zip) FROM_ZIP="$2"; shift 2 ;;
    --dest) DEST="$2"; shift 2 ;;
    --wait-pid) WAIT_PID="$2"; shift 2 ;;
    --no-open) NO_OPEN=1; shift ;;
    *) echo "Unknown option: $1" >&2; exit 1 ;;
  esac
done

if [ "$(uname -s)" != "Darwin" ]; then
  echo "ERROR: このインストーラは macOS 用です。Windows は README を参照してください。" >&2; exit 1
fi
OS_MAJOR="$(sw_vers -productVersion | cut -d. -f1)"
if [ "$OS_MAJOR" -lt 13 ]; then
  echo "ERROR: WindowRec は macOS 13 以降が必要です（このMac: $(sw_vers -productVersion)）。" >&2; exit 1
fi
case "$DEST" in
  /*/WindowRec.app) ;;
  *) echo "ERROR: --dest は WindowRec.app で終わる絶対パスにしてください: $DEST" >&2; exit 1 ;;
esac

STAGE="$(mktemp -d /tmp/windowrec-install.XXXXXX)"
trap 'rm -rf "$STAGE"' EXIT

# 1. ビルド済みアプリを取得
if [ -n "$FROM_ZIP" ]; then
  [ -f "$FROM_ZIP" ] || { echo "ERROR: zip が見つかりません: $FROM_ZIP" >&2; exit 1; }
  cp -p "$FROM_ZIP" "$STAGE/app.zip"
else
  echo "==> 最新版をダウンロードしています ($REPO)…"
  /usr/bin/curl -fsSL --retry 3 --retry-delay 2 --connect-timeout 20 \
    -o "$STAGE/app.zip" "https://github.com/$REPO/releases/latest/download/WindowRec-mac.zip" \
    || { echo "ERROR: $REPO の最新リリースから WindowRec-mac.zip を取得できませんでした" >&2; exit 1; }
fi
mkdir -p "$STAGE/x"
/usr/bin/ditto -x -k "$STAGE/app.zip" "$STAGE/x"
APP="$STAGE/x/WindowRec.app"
[ -x "$APP/Contents/MacOS/WindowRec" ] || { echo "ERROR: パッケージの構成が不正です" >&2; exit 1; }
VERSION="$(/usr/libexec/PlistBuddy -c 'Print :CFBundleShortVersionString' "$APP/Contents/Info.plist" 2>/dev/null || echo '?')"
/usr/bin/xattr -cr "$APP" 2>/dev/null || true

# 2. このMac専用の署名を付ける（初回だけ証明書を作る）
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
    -keyout "$tmp/key.pem" -out "$tmp/cert.pem" -config "$tmp/cfg" >/dev/null 2>&1 &&
  /usr/bin/openssl pkcs12 -export -inkey "$tmp/key.pem" -in "$tmp/cert.pem" \
    -name "$IDENTITY" -out "$tmp/id.p12" -passout pass:windowrec >/dev/null 2>&1 &&
  /usr/bin/security import "$tmp/id.p12" -k "$KEYCHAIN" -P windowrec -T /usr/bin/codesign >/dev/null 2>&1
  local rc=$?
  rm -rf "$tmp"
  return $rc
}

# WINDOWREC_ADHOC=1 なら証明書を使わずアドホック署名にする（CI など、キーチェーンを使えない環境向け）
if [ "${WINDOWREC_ADHOC:-0}" != 1 ] && ! /usr/bin/security find-certificate -c "$IDENTITY" "$KEYCHAIN" >/dev/null 2>&1; then
  echo "==> 署名用の証明書を作成します（初回のみ）"
  make_identity || true
fi
if [ "${WINDOWREC_ADHOC:-0}" != 1 ] && /usr/bin/codesign --force --sign "$IDENTITY" "$APP" 2>/dev/null; then
  SIGNED="stable"
else
  /usr/bin/codesign --force --sign - "$APP"
  SIGNED="adhoc"
fi

# 3. 動いている WindowRec を終了して入れ替える
if [ -n "$WAIT_PID" ]; then
  kill "$WAIT_PID" 2>/dev/null || true
else
  /usr/bin/pkill -x WindowRec 2>/dev/null || true
fi
for _ in 1 2 3 4 5 6 7 8 9 10 11 12 13 14 15 16 17 18 19 20; do
  if [ -n "$WAIT_PID" ]; then
    kill -0 "$WAIT_PID" 2>/dev/null || break
  else
    /usr/bin/pgrep -x WindowRec >/dev/null 2>&1 || break
  fi
  sleep 0.25
done

mkdir -p "$(dirname "$DEST")"
rm -rf "$DEST"
/usr/bin/ditto "$APP" "$DEST"

echo "==> WindowRec $VERSION を入れました: $DEST"
if [ "$SIGNED" = "adhoc" ]; then
  echo "NOTE: 署名用の証明書を使えなかったため、アップデートのたびに画面収録の許可が必要になります。"
fi
echo "    初回は「画面収録とシステムオーディオ録音」の許可を求められます。許可したら、メニューバーの ◉ から「WindowRecを再起動」を選んでください。"

if [ "$NO_OPEN" = 0 ]; then
  /usr/bin/open "$DEST"
fi
