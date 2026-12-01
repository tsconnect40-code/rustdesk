#!/usr/bin/env bash
# TS원격 원격 업데이트 서명 키 만들기 (Git Bash에서 실행)
#
#   bash ts-update-keygen.sh main   /e/ts-keys    <- 평소 키 (USB 등)
#   bash ts-update-keygen.sh backup /f/ts-keys    <- 예비 키 (외장 SSD 등)
#
# - 키 파일은 처음부터 암호로 잠근 상태로만 저장돼요 (잠기지 않은 키는 디스크에 안 남아요).
# - 암호는 화면에 안 보이고, 어디에도 저장되지 않아요. 잊으면 그 키는 못 써요.
# - 마지막에 나오는 "공개 키" 한 줄만 Claude에게 보내 주세요. 공개 키는 알려져도 안전해요.
# - 평소 키 파일은 다른 곳에 한 벌 더 복사해 두세요 (백업).
set -euo pipefail

name=${1:-}
dir=${2:-}
if [[ "$name" != main && "$name" != backup ]] || [[ -z "$dir" ]]; then
  echo "사용법: bash ts-update-keygen.sh main|backup <저장 폴더>"
  exit 1
fi
mkdir -p "$dir"
out="$dir/ts-update-$name.key.pem"
if [[ -e "$out" ]]; then
  echo "이미 있어요: $out (덮어쓰지 않아요)"
  exit 1
fi

read -rs -p "키 암호 (12자 이상): " p1; echo
read -rs -p "한 번 더: " p2; echo
if [[ "$p1" != "$p2" ]]; then echo "두 암호가 달라요"; exit 1; fi
if (( ${#p1} < 12 )); then echo "12자 이상으로 정해 주세요"; exit 1; fi

tmp="$out.tmp"
trap 'rm -f "$tmp"' EXIT
# Encrypted from the start, then re-wrapped with the stronger scrypt key derivation.
printf '%s\n' "$p1" | openssl genpkey -algorithm ed25519 -aes-256-cbc -pass stdin -out "$tmp"
printf '%s\n%s\n' "$p1" "$p1" |
  openssl pkcs8 -topk8 -scrypt -v2 aes-256-cbc -in "$tmp" -passin stdin -passout stdin -out "$out"
rm -f "$tmp"

pub=$(printf '%s\n' "$p1" | openssl pkey -in "$out" -passin stdin -pubout -outform DER |
  tail -c 32 | od -An -tu1 | tr -s ' \n' ' ' | sed 's/^ //; s/ $//; s/ /, /g')
unset p1 p2

echo
echo "키 파일: $out"
echo "공개 키 - 아래 한 줄을 Claude에게 보내 주세요:"
echo "ts-$name: [$pub]"
