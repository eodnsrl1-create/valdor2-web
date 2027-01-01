#!/bin/sh
# 발도르 2.0 되돌리기(NAS)
#   sudo valdor2-rollback                 바로 앞 판의 서버로. 저장은 그대로 둔다
#   sudo valdor2-rollback --save          되살릴 수 있는 저장 사본 보기
#   sudo valdor2-rollback --save <이름>   저장을 그 사본으로. 그 뒤에 한 일은 사라지므로 한 번 더 묻는다
set -eu
umask 077
[ "$(id -u)" = 0 ] || { echo "앞에 sudo를 붙여 실행하세요"; exit 2; }
ROOT="${V2_ROOT:-/volume1/docker/valdor2}"; LOG="${V2_LOG:-/volume1/docker/ops_logs/valdor2}"; BIN="${V2_BIN:-/usr/local/bin}"; WAIT="${V2_WAIT:-3}"
D="$ROOT/data"; NAME=valdor2-app; URL=http://127.0.0.1:2570/healthz; LOCK="$ROOT/.updating"
case "${1:-}" in
'')
  # 기록의 마지막 성공은 '때 옛것 -> 새것 ok'다. 그 옛것으로 돌아간다
  OLD=$(sed -n 's/.* \([0-9a-f]\{7\}\) -> [0-9a-f]\{7\} ok$/\1/p' "$LOG/update.log" 2>/dev/null | tail -n 1)
  case "$OLD" in ''|0000000) echo "돌아갈 앞 판이 없습니다"; exit 1 ;; esac
  echo "$OLD 로 돌아갑니다. 저장은 그대로 둡니다"; exec "$BIN/valdor2-update" "$OLD" --now ;;
--save) ;;
*) sed -n '3,5s/^# *//p' "$0"; exit 2 ;;
esac
list() { for f in "$D"/backup/valdor2-*.sqlite; do [ -e "$f" ] && basename "$f"; done; for f in "$LOG"/db_backup/*_pre_*/valdor2.sqlite; do [ -e "$f" ] && basename "$(dirname "$f")"; done; return 0; }
PICK="${2:-}"
if [ -z "$PICK" ]; then echo "날마다 만든 사본과 갱신 직전 사본입니다."; list; echo "되살리려면: sudo valdor2-rollback --save <위의 이름 하나>"; exit 0; fi
list | grep -qxF -- "$PICK" || { echo "그런 사본이 없습니다: $PICK"; exit 1; }
case "$PICK" in *.sqlite) FROM="$D/backup/$PICK" ;; *) FROM="$LOG/db_backup/$PICK/valdor2.sqlite" ;; esac
echo "저장을 $PICK 때로 되돌립니다. 그 뒤에 모두가 한 일(물건, 골드, 땅, 인물)은 사라집니다."
printf '정말 하려면 yes를 적고 엔터: '; IFS= read -r YES || true; [ "$YES" = yes ] || { echo "그만두었습니다. 바뀐 것 없음"; exit 1; }
mkdir "$LOCK" 2>/dev/null || { echo "갱신이 돌고 있습니다. 아니라면: sudo rmdir $LOCK"; exit 75; }
trap 'rmdir "$LOCK"' EXIT
OUT="$LOG/db_backup/$(date +%Y%m%d_%H%M%S)_before_restore"; mkdir -p "$LOG/db_backup"; mkdir "$OUT"
stop() {
  running=$(docker inspect -f '{{.State.Running}}' "$NAME" 2>/dev/null) || running=
  docker stop -t 20 $NAME >/dev/null || return $?
  if [ "$running" = true ] && rc=$(docker inspect -f '{{.State.ExitCode}}' "$NAME" 2>/dev/null) && [ "$rc" -ne 0 ] 2>/dev/null; then
    msg="서버가 마지막 저장을 마치지 못하고 꺼졌습니다. 끄기 직전에 한 일이 빠졌을 수 있습니다."
    echo "$msg"; echo "$(date '+%F %T') $msg" >> "$LOG/update.log" || true
  fi
}
phase=move
back() {
  trap - EXIT INT TERM HUP; set +e; ok=yes
  if [ "$phase" = move ] || stop 2>/dev/null; then
    echo "되살리지 못했습니다. 원래 저장으로 돌려놓습니다"
    for x in '' -wal -shm; do
      f="valdor2.sqlite$x"
      if [ "$phase" = restore ]; then rm -f "$D/$f" || { ok=no; continue; }; fi
      if [ -e "$OUT/$f" ] && [ ! -e "$D/$f" ]; then cp -a "$OUT/$f" "$D/" || ok=no; fi
    done
    if [ "$ok" = yes ]; then docker start $NAME >/dev/null; else echo "원래 저장을 다 돌려놓지 못해 서버를 켜지 않았습니다. 사본: $OUT"; fi
  else echo "서버를 멈추지 못해 원래 저장을 돌려놓지 못했습니다. 원래 저장은 여기 있습니다: $OUT"
  fi
  rmdir "$LOCK"; exit 1
}
trap back EXIT INT TERM HUP
stop
# 지금 저장은 지우지 않고 옮겨 둔다. -wal을 남긴 채 본 파일만 바꾸면 두 저장이 섞여 깨진다
for x in '' -wal -shm; do if [ -e "$D/valdor2.sqlite$x" ]; then mv "$D/valdor2.sqlite$x" "$OUT/"; fi; done
phase=restore
for x in '' -wal -shm; do if [ -e "$FROM$x" ]; then cp "$FROM$x" "$D/valdor2.sqlite$x"; chown 1000:1000 "$D/valdor2.sqlite$x"; fi; done
docker start $NAME >/dev/null; i=0; ok=no
while [ $i -lt "${V2_TRIES:-10}" ] && [ $ok = no ]; do i=$((i + 1)); sleep "$WAIT"; state=$(curl -fsS --max-time 3 "$URL" 2>/dev/null || true); case "$state" in *'"ok":true'*) ok=yes ;; esac; done
[ $ok = yes ]
trap - INT TERM HUP; trap 'rmdir "$LOCK"' EXIT
echo "$(date '+%F %T') restore $PICK ok" >> "$LOG/update.log"; echo "되살렸습니다: $PICK"; echo "바꾸기 전 저장은 여기 있습니다: $OUT"
