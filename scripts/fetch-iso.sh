#!/usr/bin/env bash
# ============================================================
#  fetch-iso.sh — 从构建服务器并行拉取 ISO 到本地
#
#  构建机上行带宽往往被限速（实测单连接 20KB/s，12 连接可到 200KB/s 以上），
#  所以这里按块分片、多连接并发拉，最后拼接并校验 sha256。
#
#  用法:
#     ./scripts/fetch-iso.sh <user@host> amd64 [端口] [并发数]
#     ./scripts/fetch-iso.sh ibssh_xxx@ssh.instabox.sh arm64 2222 12
# ============================================================
set -Eeuo pipefail

HOST="${1:?用法: $0 <user@host> <amd64|arm64> [port] [streams]}"
ARCH="${2:?需要架构: amd64 或 arm64}"
PORT="${3:-22}"
STREAMS="${4:-12}"

SRC="/data/workspace/yunxiao-os/out"
DST="$(cd "$(dirname "$0")/.." && pwd)/out"
IMG="yunxiaoos-1.0-minimal-${ARCH}.iso"
SSH_OPTS=(-p "$PORT" -o StrictHostKeyChecking=no -o BatchMode=yes)

mkdir -p "$DST"

echo "==> 读取远端镜像信息"
SIZE=$(ssh "${SSH_OPTS[@]}" "$HOST" "stat -c %s '$SRC/$IMG'")
EXPECT=$(ssh "${SSH_OPTS[@]}" "$HOST" "cut -d' ' -f1 '$SRC/$IMG.sha256'")
CHUNK_MB=$(( (SIZE / 1048576 + STREAMS - 1) / STREAMS + 1 ))
echo "    大小 ${SIZE}B，分 ${STREAMS} 块 × ${CHUNK_MB}MB"

echo "==> 并发下载"
pids=()
for i in $(seq 0 $((STREAMS - 1))); do
    (
        ssh "${SSH_OPTS[@]}" "$HOST" \
            "dd if='$SRC/$IMG' bs=1M skip=$((i * CHUNK_MB)) count=$CHUNK_MB status=none" \
            > "$DST/.$IMG.part$i"
    ) &
    pids+=($!)
done
for pid in "${pids[@]}"; do wait "$pid"; done

echo "==> 拼接"
cat $(for i in $(seq 0 $((STREAMS - 1))); do echo "$DST/.$IMG.part$i"; done) > "$DST/$IMG"
rm -f "$DST/.$IMG".part*

echo "==> 校验"
GOT=$(sha256sum "$DST/$IMG" | cut -d' ' -f1)
if [ "$GOT" = "$EXPECT" ]; then
    echo "    OK  $IMG  ($(du -h "$DST/$IMG" | cut -f1))"
    echo "    sha256 $GOT"
else
    echo "    校验失败：期望 $EXPECT，实际 $GOT" >&2
    exit 1
fi
