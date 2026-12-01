#!/usr/bin/env bash
# TS원격 원격 업데이트 서명 (Git Bash에서 실행, 새 PC 버전을 낼 때마다)
#
#   bash ts-sign-update.sh /c/AWS/설치파일/TSRemote-1.5.3-b14-install.exe /e/ts-keys/ts-update-main.key.pem
#   (예비 키로 서명할 때만 끝에 backup 을 붙여요)
#
# 설치 파일과 같은 폴더에 두 파일이 생겨요. 설치 파일과 함께 서버 다운로드 폴더에 올려요.
#   .ts-win-update.json  업데이트 정보 (b번호, 크기, SHA-256, 받을 주소)
#   .ts-win-update.sig   그 정보에 대한 서명
# PC는 서명이 맞고, b번호가 더 높고, 받은 파일의 크기·SHA-256이 같을 때만 설치해요.
set -euo pipefail

exe=${1:-}
key=${2:-}
kid="ts-${3:-main}"
if [[ ! -f "$exe" || ! -f "$key" ]] || [[ "$kid" != ts-main && "$kid" != ts-backup ]]; then
  echo "사용법: bash ts-sign-update.sh <설치파일.exe> <키 파일> [main|backup]"
  exit 1
fi
build=$(basename "$exe" | sed -n 's/.*-b\([0-9][0-9]*\)-install\.exe$/\1/p')
if [[ -z "$build" ]]; then
  echo "파일 이름에서 b번호를 못 찾았어요 (예: TSRemote-1.5.3-b14-install.exe)"
  exit 1
fi
size=$(stat -c %s "$exe")
sha=$(sha256sum "$exe" | cut -d' ' -f1)
issued=$(date +%Y-%m-%dT%H:%M:%S%:z)
outdir=$(dirname "$exe")

# Must stay byte-for-byte what is signed: no spaces, no trailing newline.
meta="{\"app\":\"tsremote\",\"platform\":\"windows\",\"arch\":\"x86_64\",\"build\":$build,\"url\":\"https://rd.tsconnect.kr/api/ts-app/exe\",\"size\":$size,\"sha256\":\"$sha\",\"issued_at\":\"$issued\"}"

tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
{ printf 'TSRemote update v1\n'; printf '%s' "$meta"; } > "$tmp/msg"

read -rs -p "키 암호: " p; echo
printf '%s\n' "$p" | openssl pkeyutl -sign -rawin -inkey "$key" -passin stdin -in "$tmp/msg" -out "$tmp/sig"
printf '%s\n' "$p" | openssl pkey -in "$key" -passin stdin -pubout -out "$tmp/pub.pem"
unset p
openssl pkeyutl -verify -rawin -pubin -inkey "$tmp/pub.pem" -sigfile "$tmp/sig" -in "$tmp/msg" > /dev/null

printf '%s' "$meta" > "$outdir/.ts-win-update.json"
printf '{"key_id":"%s","algorithm":"ed25519","signature":"%s"}' "$kid" "$(base64 -w0 "$tmp/sig")" \
  > "$outdir/.ts-win-update.sig"

echo
echo "서명했어요: b$build ($kid)"
echo "  크기    $size"
echo "  SHA-256 $sha"
echo "  $outdir/.ts-win-update.json"
echo "  $outdir/.ts-win-update.sig"
echo "설치 파일과 이 두 파일을 서버 다운로드 폴더에 함께 올려 주세요."
