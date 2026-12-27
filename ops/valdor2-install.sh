#!/bin/sh
# 발도르 2.0 NAS 첫 설치. 다시 실행해도 저장은 그대로다. 받아서 실행하는 한 줄은 tools/publish-web.sh가 끝날 때 보여 준다.
#   sudo sh valdor2-install.sh <GitHub 계정>
set -eu
[ "$(id -u)" = 0 ] || { echo "앞에 sudo를 붙여 실행하세요"; exit 2; }
OWNER="${1:-${V2_OWNER:-}}"
case "$OWNER" in ''|*[!a-z0-9-]*) echo "사용법: sudo sh valdor2-install.sh <GitHub 계정(소문자)>"; exit 2 ;; esac
ROOT="${V2_ROOT:-/volume1/docker/valdor2}"; LOG="${V2_LOG:-/volume1/docker/ops_logs/valdor2}"; BIN="${V2_BIN:-/usr/local/bin}"
P="${V2_FROM:-https://$OWNER.github.io/valdor2-web/ops}"; IMG="ghcr.io/$OWNER/valdor2-server"; LOCAL=http://127.0.0.1:2570
TS=$(command -v tailscale || echo /usr/local/bin/tailscale); T="$ROOT/deploy/.new"
get() { curl -fsSL --max-time 30 "$P/$1" -o "$2" || { echo "받지 못했습니다: $P/$1"; exit 1; }; [ -s "$2" ] || { echo "빈 파일입니다: $1"; exit 1; }; }

echo "[1/5] 자리 확인"
docker version --format '도커 {{.Server.Version}}'; docker compose version; free -m 2>/dev/null | sed -n 1,2p || true
if ! docker inspect valdor2-app >/dev/null 2>&1; then
  if curl -s --max-time 2 "$LOCAL/" >/dev/null 2>&1; then echo "2570 포트를 다른 프로그램이 쓰고 있습니다. 바꾼 것 없이 멈춥니다"; exit 1; fi
fi

echo "[2/5] 폴더와 파일"
mkdir -p "$ROOT/deploy" "$ROOT/data" "$LOG/db_backup" "$BIN"; chown 1000:1000 "$ROOT/data" "$LOG"; chmod 700 "$ROOT/data"
rm -rf "$T"; mkdir "$T"; trap 'rm -rf "$T"' EXIT
for f in valdor2-image.sh valdor2-update.sh valdor2-rollback.sh compose.yml valdor2.conf server-sha.txt; do get "$f" "$T/$f"; done
SHA=$(tr -cd '0-9a-f' < "$T/server-sha.txt" | cut -c1-7); [ ${#SHA} = 7 ] || { echo "올릴 서버의 번호를 읽지 못했습니다"; exit 1; }
SERVER=$(sed -n 's/^V2_SERVER=//p' "$T/valdor2.conf"); ORIGINS=$(sed -n 's/^V2_ORIGINS=//p' "$T/valdor2.conf")
case "$SERVER" in wss://*:10000/valdor2/ws) ;; *) echo "서버 주소가 wss://이름:10000/valdor2/ws 꼴이 아닙니다: $SERVER"; exit 1 ;; esac
for n in image update rollback; do cp "$T/valdor2-$n.sh" "$BIN/valdor2-$n"; chmod 755 "$BIN/valdor2-$n"; done
F="$ROOT/deploy/docker-compose.yml"; E="$ROOT/deploy/.env"
if [ -f "$F" ] && ! cmp -s "$T/compose.yml" "$F"; then cp "$F" "$F.$(date +%Y%m%d_%H%M%S)"; echo "컨테이너 설정이 바뀌어 옛 것을 옆에 남깁니다"; fi
cp "$T/compose.yml" "$F"
[ -f "$E" ] || printf 'V2_OWNER=%s\nV2_SHA=0000000\nV2_ORIGINS=%s\nV2_ROOT=%s\nV2_LOG=%s\n' "$OWNER" "$ORIGINS" "$ROOT" "$LOG" > "$E"

echo "[3/5] 서버 이미지 마련하기 $SHA"
code=0; "$BIN/valdor2-image" "$SHA" "$OWNER" || code=$?
[ $code = 0 ] || [ $code = 3 ] || exit 1
if [ $code = 3 ]; then
  echo "GitHub 토큰이 필요합니다. read:packages 권한 하나면 됩니다."
  printf '토큰을 붙여넣고 엔터(화면에 보이지 않습니다): '; stty -echo 2>/dev/null || true; IFS= read -r K || true; stty echo 2>/dev/null || true; echo
  printf '%s' "$K" | docker login ghcr.io -u "$OWNER" --password-stdin >/dev/null || { echo "로그인하지 못했습니다. 토큰을 확인하고 다시 실행하세요"; exit 1; }; K=
  docker pull -q "$IMG:sha-$SHA" >/dev/null || { echo "이미지를 받지 못했습니다: sha-$SHA"; exit 1; }
fi

echo "[4/5] 서버 켜기"
"$BIN/valdor2-update" "$SHA"

echo "[5/5] 바깥 길 열기"
# 다른 게임도 같은 10000번을 쓴다. 길 하나를 더하기만 하고, 앞뒤 상태를 파일로 남겨 견준다. serve와 reset은 다른 게임의 길을 지우므로 쓰지 않는다
"$TS" funnel status > "$LOG/funnel_before.txt" 2>&1 || true
if grep -q "/valdor2 .*$LOCAL" "$LOG/funnel_before.txt"; then echo "이미 열려 있습니다"
else "$TS" funnel --bg --https=10000 --set-path=/valdor2 "$LOCAL" || { echo "길을 열지 못했습니다. 이 화면을 그대로 보내 주세요"; exit 1; }; fi
"$TS" funnel status > "$LOG/funnel_after.txt" 2>&1 || true
# 새 길이 더 길면 빈칸 맞춤이 달라지므로 빈칸은 하나로 줄여 견준다
for f in before after; do grep -E 'proxy|Funnel on' "$LOG/funnel_$f.txt" | tr -s ' ' > "$T/$f" || true; done
while IFS= read -r line; do grep -qxF -- "$line" "$T/after" || { echo "먼저 있던 길이 사라졌습니다: $line"; echo "이 화면을 그대로 보내 주세요"; exit 1; }; done < "$T/before"
URL=$(printf '%s' "$SERVER" | sed 's#^wss#https#; s#/ws$#/healthz#'); i=0
while [ $i -lt "${V2_TRIES:-10}" ]; do
  i=$((i + 1)); state=$(curl -fsS --max-time 10 "$URL" 2>/dev/null || true)
  case "$state" in *"\"sha\":\"$SHA\""*) echo "바깥에서 본 서버: $state"; echo "설치 완료"; exit 0 ;; esac; sleep "${V2_WAIT:-3}"
done
echo "서버는 켜졌는데 바깥에서 아직 보이지 않습니다. 1~2분 뒤 이 주소를 열어 보세요: $URL"; exit 1
