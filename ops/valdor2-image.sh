#!/bin/sh
# 서버 이미지 마련하기(NAS). 설치와 갱신이 부른다: sudo valdor2-image <커밋 7자리> <GitHub 계정>
#   이미 있으면 그대로 쓴다 → PC가 보낸 묶음이 있으면 이 NAS에서 만든다 → 없으면 ghcr.io에서 받는다
# 묶음은 지문이 웹 저장소에 적힌 것과 같을 때만 쓴다
# 끝 번호: 0 마련됨, 1 묶음이 이상하거나 만들지 못함, 2 잘못 부름, 3 묶음도 없고 받지도 못함
set -eu
SHA="${1:-}"; OWNER="${2:-}"
case "$SHA" in [0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]) ;; *) echo "사용법: sudo valdor2-image <커밋 7자리> <GitHub 계정>"; exit 2 ;; esac
case "$OWNER" in ''|*[!a-z0-9-]*) echo "사용법: sudo valdor2-image <커밋 7자리> <GitHub 계정>"; exit 2 ;; esac
ROOT="${V2_ROOT:-/volume1/docker/valdor2}"; LOG="${V2_LOG:-/volume1/docker/ops_logs/valdor2}"
P="${V2_FROM:-https://$OWNER.github.io/valdor2-web/ops}"; IMG="ghcr.io/$OWNER/valdor2-server:sha-$SHA"; N="valdor2-server-$SHA.tgz"
if docker image inspect "$IMG" >/dev/null 2>&1; then exit 0; fi
PACK=; TS=$(command -v tailscale || echo /usr/local/bin/tailscale)
find_pack() { for f in "$ROOT/in/$N" "${V2_DROP:-/volume1/Taildrop}/$N" /volume[0-9]*/Taildrop/"$N"; do if [ -f "$f" ]; then PACK="$f"; return 0; fi; done; return 1; }
# Taildrop 공유 폴더가 없는 NAS에서는 받은 파일이 Tailscale 안에 머문다. 꺼내야 보인다
if ! find_pack; then
  mkdir -p "$ROOT/in"; "$TS" file get --conflict=rename "$ROOT/in" >/dev/null 2>&1 || true
  if [ -n "$(ls -A "$ROOT/in" 2>/dev/null)" ]; then echo "Tailscale로 받아 둔 파일을 $ROOT/in 으로 꺼냈습니다"; fi
  find_pack || true
fi
if [ -z "$PACK" ]; then docker pull -q "$IMG" >/dev/null 2>&1 && exit 0; echo "PC가 보낸 묶음이 없고 ghcr.io에서도 받지 못했습니다: $N"; exit 3; fi

echo "묶음을 찾았습니다: $PACK"
WANT=$(curl -fsSL --max-time 30 "$P/server-pack.txt" 2>/dev/null | sed -n "s/^$SHA \([0-9a-f]\{64\}\)\$/\1/p") || true
[ -n "$WANT" ] || { echo "이 번호의 지문이 웹 저장소에 없습니다: $SHA"; exit 1; }
[ "$(sha256sum "$PACK" | cut -d' ' -f1)" = "$WANT" ] || { echo "묶음의 지문이 다릅니다. 다 받지 못했거나 다른 파일입니다. PC에서 다시 보내 주세요"; exit 1; }
D=$(mktemp -d "$ROOT/.build.XXXXXX"); trap 'rm -rf "$D"' EXIT
tar -xzf "$PACK" -C "$D"
echo "이 NAS에서 이미지를 만듭니다. 처음에는 몇 분 걸립니다"
if ! docker build -f "$D/deploy/Dockerfile" --build-arg "BUILD_SHA=$SHA" -t "$IMG" "$D" > "$LOG/build.log" 2>&1; then
  tail -n 15 "$LOG/build.log"; echo "이미지를 만들지 못했습니다. 이 화면을 그대로 보내 주세요"; exit 1
fi
echo "이미지를 만들었습니다"
