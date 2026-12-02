#!/bin/bash
# 分块并行拉取远程 ISO（服务器上行受限，靠多连接叠加带宽）
# 用法: fetch-parallel.sh <iso文件名> <sha256> <字节数> [并发数] [本轮预算秒]
# 支持中断续传：已下载并通过大小校验的分块会跳过，重复执行即可继续。
set -u

HOST_USER="ibssh_3ax3aqy5shjplr6iygmidrmcmi@ssh.instabox.sh"
PORT=2222
REMOTE_DIR="/data/workspace/yunxiao-os/out"
OUT="/c/Users/Administrator/WorkBuddy/2026-12-02-13-33-47/yunxiao-os/out"

NAME=${1:?需要 ISO 文件名}
WANT_SHA=${2:?需要目标 sha256}
SIZE=${3:?需要文件字节数}
CONC=${4:-128}
BUDGET=${5:-400}

SRC="$REMOTE_DIR/$NAME"
CH=1048576                      # 每块 1MB（必须与 dd 的 bs=1M 对齐）

SSHO="-p $PORT -o StrictHostKeyChecking=no -o UserKnownHostsFile=/dev/null -o BatchMode=yes -o LogLevel=ERROR -o ConnectTimeout=20"

CD="$OUT/.chunks-$NAME"
mkdir -p "$CD" || exit 1
NCH=$(( (SIZE + CH - 1) / CH ))

export HOST_USER SSHO SRC CD CH SIZE

fetch_one() {
    i=$1
    f="$CD/$i"
    off=$(( i * CH ))
    want=$CH
    if [ $((off + want)) -gt "$SIZE" ]; then want=$((SIZE - off)); fi
    if [ -f "$f" ] && [ "$(stat -c %s "$f" 2>/dev/null)" = "$want" ]; then
        return 0
    fi
    cnt=$(( (want + 1048575) / 1048576 ))
    skip=$(( off / 1048576 ))
    timeout 240 ssh $SSHO "$HOST_USER" "dd if=$SRC bs=1M skip=$skip count=$cnt status=none" \
        > "$CD/.tmp$i" 2>/dev/null
    s=$(stat -c %s "$CD/.tmp$i" 2>/dev/null || echo 0)
    if [ "$s" = "$want" ]; then
        mv -f "$CD/.tmp$i" "$f"
    else
        rm -f "$CD/.tmp$i"
    fi
}
export -f fetch_one

count_done() {
    # 已完成的分块均为纯数字文件名，隐藏的 .tmp* 不计入
    ls "$CD" 2>/dev/null | wc -l
}

done_n=$(count_done)
echo "分块状态: $done_n / $NCH"

DEADLINE=$(( $(date +%s) + BUDGET ))
stall=0
while [ "$done_n" -lt "$NCH" ]; do
    if [ "$(date +%s)" -ge "$DEADLINE" ]; then
        echo "本轮预算用尽，已下载 $done_n / $NCH，重新执行可续传"
        exit 2
    fi
    missing=""
    for i in $(seq 0 $((NCH - 1))); do
        [ -f "$CD/$i" ] || missing="$missing $i"
    done
    n_missing=$(echo $missing | wc -w)
    echo "[$(date +%H:%M:%S)] 待下载 $n_missing 块，并发 $CONC"
    # 用 bash 自带任务池限流（Git Bash 的 xargs -I 有 arg_max 断言缺陷）
    for idx in $missing; do
        while [ "$(jobs -rp | wc -l)" -ge "$CONC" ]; do sleep 0.3; done
        fetch_one "$idx" &
    done
    wait
    prev=$done_n
    done_n=$(count_done)
    echo "[$(date +%H:%M:%S)] 进度 $done_n / $NCH ($((done_n * CH / 1048576)) MB / $((SIZE / 1048576)) MB)"
    if [ "$done_n" = "$prev" ]; then
        stall=$(( stall + 1 ))
        [ "$stall" -ge 3 ] && { echo "连续 3 轮无进展，中止"; exit 5; }
    else
        stall=0
    fi
done

echo "全部分块就绪，开始拼接"
: > "$OUT/$NAME"
for i in $(seq 0 $((NCH - 1))); do
    cat "$CD/$i" >> "$OUT/$NAME" || { echo "拼接失败于块 $i"; exit 3; }
done

GOT=$(sha256sum "$OUT/$NAME" | cut -d' ' -f1)
if [ "$GOT" = "$WANT_SHA" ]; then
    echo "OK $NAME $GOT"
    rm -rf "$CD"
    exit 0
else
    echo "MISMATCH exp=$WANT_SHA got=$GOT"
    rm -f "$OUT/$NAME"
    exit 4
fi
