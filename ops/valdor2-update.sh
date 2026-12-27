#!/bin/sh
# 발도르 2.0 서버 갱신(NAS): sudo valdor2-update <커밋 7자리> [--now]
# 이미지 마련하기 → 접속한 사람 확인 → 멈춤 → 저장 사본 → 번호 바꾸기 → 상태 확인 → 안 되면 이전 이미지로 되돌림
# 2570의 이 서버만 다룬다. 다른 컨테이너와 바깥 길은 건드리지 않는다
# 끝 번호: 0 성공, 1 실패(되돌렸거나 이미지를 못 받음), 2 잘못 부름, 75 접속한 사람이 있거나 다른 갱신이 도는 중
set -eu
umask 077
SHA="${1:-}"; NOW="${2:-}"
ROOT="${V2_ROOT:-/volume1/docker/valdor2}"; LOG="${V2_LOG:-/volume1/docker/ops_logs/valdor2}"; WAIT="${V2_WAIT:-3}"
F="$ROOT/deploy/docker-compose.yml"; E="$ROOT/deploy/.env"; NAME=valdor2-app; URL=http://127.0.0.1:2570/healthz
case "$SHA" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) echo "사용법: sudo valdor2-update <커밋 7자리> [--now]"; exit 2 ;; esac
[ "$(id -u)" = 0 ] || { echo "앞에 sudo를 붙여 실행하세요"; exit 2; }
for f in "$F" "$E"; do [ -f "$f" ] || { echo "설정 파일이 없습니다: $f"; exit 2; }; done
LOCK="$ROOT/.updating"
mkdir "$LOCK" 2>/dev/null || { echo "다른 갱신이 돌고 있습니다. 아니라면: sudo rmdir $LOCK"; exit 75; }
trap 'rmdir "$LOCK"' EXIT
OLD=$(sed -n 's/^V2_SHA=\([0-9a-f]\{7\}\)$/\1/p' "$E"); OWNER=$(sed -n 's/^V2_OWNER=//p' "$E")
[ -n "$OLD" ] && [ -n "$OWNER" ] || { echo "V2_SHA나 V2_OWNER를 읽지 못했습니다: $E"; exit 2; }
health() { curl -fsS --max-time 3 "$URL" 2>/dev/null || true; }
up() { docker compose -f "$F" up -d --no-build app; }
# 켜졌다는 말만 믿지 않는다. 상태에 이 커밋이 보여야 한다
good() {
  i=0
  while [ $i -lt "${V2_TRIES:-10}" ]; do
    i=$((i + 1)); sleep "$WAIT"; state=$(health)
    case "$state" in *'"ok":true'*) case "$state" in *"\"sha\":\"$1\""*) case "$state" in *'"storage":"sqlite"'*) return 0 ;; esac ;; esac ;; esac
  done
  return 1
}
FIRST=no; [ "$OLD" = 0000000 ] && FIRST=yes
if [ "$OLD" = "$SHA" ] && good "$SHA"; then echo "이미 $SHA 입니다"; exit 0; fi
"${V2_BIN:-/usr/local/bin}/valdor2-image" "$SHA" "$OWNER" || { echo "이미지를 받지 못했습니다: sha-$SHA"; exit 1; }
if [ $FIRST = no ] && [ "$NOW" != --now ]; then
  state=$(health)
  case "$state" in ''|*'"clients":0'*) ;; *) echo "접속한 사람이 있습니다. 그래도 하려면 끝에 --now를 붙이세요"; exit 75 ;; esac
fi
B="$LOG/db_backup/$(date +%Y%m%d_%H%M%S)_pre_$SHA"; mkdir -p "$B"; cp "$E" "$B/env"
rollback() {
  trap - EXIT INT TERM HUP; set +e
  echo "$SHA 로 바꾸지 못했습니다. $OLD 로 되돌립니다. 사본: $B"
  docker logs --tail 40 $NAME > "$B/failed.log" 2>&1; cp "$B/env" "$E"; code=1
  if [ $FIRST = yes ]; then docker stop -t 20 $NAME >/dev/null 2>&1; echo "처음 켜는 것이라 되돌릴 판이 없습니다. 이 화면을 그대로 보내 주세요"
  elif up && good "$OLD"; then echo "되돌렸습니다 ($OLD). 저장은 그대로입니다"
  else echo "되돌리지 못했습니다. 이 화면을 그대로 보내 주세요"; fi
  tail -n 5 "$B/failed.log"; echo "$(date '+%F %T') $OLD -> $SHA FAILED" >> "$LOG/update.log"; rmdir "$LOCK"; exit $code
}
trap rollback EXIT INT TERM HUP
if docker inspect $NAME >/dev/null 2>&1; then docker stop -t 20 $NAME >/dev/null; fi
# 멈춘 뒤에 본 파일과 -wal, -shm을 함께 베낀다. 방금 한 일은 -wal에 있을 수 있다
for f in "$ROOT"/data/valdor2.sqlite "$ROOT"/data/valdor2.sqlite-wal "$ROOT"/data/valdor2.sqlite-shm; do if [ -e "$f" ]; then cp -a "$f" "$B/"; fi; done
sed "s/^V2_SHA=.*/V2_SHA=$SHA/" "$B/env" > "$E"
up
good "$SHA"
trap - INT TERM HUP; trap 'rmdir "$LOCK"' EXIT
echo "$(date '+%F %T') $OLD -> $SHA ok" >> "$LOG/update.log"
echo "성공: $OLD → $SHA"; echo "$state"
find "$LOG/db_backup" -mindepth 1 -maxdepth 1 -type d -name '*_pre_*' -mtime +30 -exec rm -rf {} +
