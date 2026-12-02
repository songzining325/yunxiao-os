#!/usr/bin/env bash
# ============================================================
#  vm-bootstrap.sh — 在 Debian / Kali / Ubuntu 虚拟机里一键准备并构建
#
#  用法（VM 内）:
#      tar xzf yunxiao-os.tar.gz
#      cd yunxiao-os
#      bash scripts/vm-bootstrap.sh amd64     # 或 arm64 / all
#
#  会做：装构建依赖 → 调 build.sh → 把 ISO 路径打出来
# ============================================================
set -uo pipefail

ARCH_ARG="${1:-amd64}"
HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"

GRN=$'\033[32m'; YEL=$'\033[33m'; RST=$'\033[0m'
info() { printf '%s==>%s %s\n' "$GRN" "$RST" "$*"; }
warn() { printf '%s !!%s %s\n' "$YEL" "$RST" "$*"; }

[ "$(id -u)" -eq 0 ] && SUDO="" || SUDO="sudo"

info "系统: $(. /etc/os-release; echo "$PRETTY_NAME")  |  内核 $(uname -r)  |  $(nproc) 核  |  内存 $(free -h | awk '/^Mem:/{print $2}')"

# ---- 基础依赖（核心，失败即停）----
info "安装核心构建依赖"
$SUDO apt-get update -qq || warn "apt update 有警告，继续"
if ! $SUDO apt-get install -y --no-install-recommends \
        debootstrap squashfs-tools xorriso mtools dosfstools \
        rsync uuid-runtime kmod file ca-certificates; then
    echo "核心依赖安装失败，先修好 apt 再跑" >&2
    exit 1
fi

# ---- grub 相关（分组装，缺一个不致命）----
info "安装 grub 工具链"
for p in grub-common grub-pc-bin grub-efi-amd64-bin grub-efi-arm64-bin; do
    $SUDO apt-get install -y --no-install-recommends "$p" >/dev/null 2>&1 \
        && echo "    ok   $p" \
        || warn "跳过 $p（该架构可能不需要）"
done

# ---- 交叉构建 arm64 的可选依赖 ----
case "$ARCH_ARG" in
    arm64|all)
        info "arm64 目标：检查 qemu-user-static"
        if ! command -v qemu-aarch64-static >/dev/null 2>&1; then
            $SUDO apt-get install -y --no-install-recommends qemu-user-static binfmt-support >/dev/null 2>&1 \
                || warn "qemu-user-static 装不上，arm64 交叉构建会失败"
        fi
        command -v qemu-aarch64-static >/dev/null 2>&1 \
            && echo "    ok   qemu-aarch64-static" \
            || warn "缺 qemu-aarch64-static，建议改用原生 arm64 机器构建"
        ;;
esac

# ---- 磁盘余量检查 ----
AVAIL_GB=$(df -BG --output=avail "$HERE" | tail -1 | tr -dc '0-9')
info "可用空间 ${AVAIL_GB} GB"
if [ "$AVAIL_GB" -lt 8 ]; then
    warn "空间不足 8GB，squashfs 生成可能失败"
fi

# ---- 跑构建 ----
info "开始构建（首次约 15-30 分钟，xz 压缩最慢）"
exec $SUDO "$HERE/build.sh" --arch="$ARCH_ARG"
