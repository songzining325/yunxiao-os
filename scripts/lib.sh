#!/usr/bin/env bash
# ============================================================
#  YunxiaoOS - shared shell library
#  被 build.sh source，不要直接执行。
# ============================================================

# ---- 颜色 ----
if [ -t 1 ] && [ "${NO_COLOR:-}" = "" ]; then
    C_R=$'\033[31m'; C_G=$'\033[32m'; C_Y=$'\033[33m'
    C_B=$'\033[36m'; C_D=$'\033[2m';  C_0=$'\033[0m'
else
    C_R=''; C_G=''; C_Y=''; C_B=''; C_D=''; C_0=''
fi

log()  { printf '%s==>%s %s\n' "$C_B" "$C_0" "$*"; }
ok()   { printf '%s ok %s %s\n' "$C_G" "$C_0" "$*"; }
warn() { printf '%swarn%s %s\n' "$C_Y" "$C_0" "$*" >&2; }
die()  { printf '%sfail%s %s\n' "$C_R" "$C_0" "$*" >&2; exit 1; }
step() { printf '\n%s### %s%s\n' "$C_B" "$*" "$C_0"; }

require_root() {
    [ "$(id -u)" -eq 0 ] || die "需要 root：sudo ./build.sh $*"
}

# 判断命令是否存在
have() { command -v "$1" >/dev/null 2>&1; }

# ------------------------------------------------------------
# chroot 挂载管理
# ------------------------------------------------------------
chroot_mount() {
    local root="$1"
    mkdir -p "$root/proc" "$root/sys" "$root/dev" "$root/dev/pts" "$root/run"

    mountpoint -q "$root/proc"    || mount -t proc   proc "$root/proc"
    mountpoint -q "$root/sys"     || mount --rbind   /sys "$root/sys"
    mountpoint -q "$root/dev"     || mount --rbind   /dev "$root/dev"
    # --rbind /dev 已包含 /dev/pts，但某些环境需要显式挂 devpts
    mountpoint -q "$root/dev/pts" || mount -t devpts devpts "$root/dev/pts"
    mountpoint -q "$root/run"     || mount --rbind   /run "$root/run" 2>/dev/null || true
}

chroot_umount() {
    local root="$1"
    [ -d "$root" ] || return 0
    for m in run dev/pts dev sys proc; do
        if mountpoint -q "$root/$m" 2>/dev/null; then
            umount -l "$root/$m" 2>/dev/null || umount -R "$root/$m" 2>/dev/null || true
        fi
    done
}

# 在 rootfs 里执行命令（干净环境）
in_chroot() {
    local root="$1"; shift
    chroot "$root" /usr/bin/env -i \
        HOME=/root \
        TERM=xterm \
        PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin \
        DEBIAN_FRONTEND=noninteractive \
        DEBCONF_NONINTERACTIVE_SEEN=true \
        LC_ALL=C \
        LANG=C \
        "$@"
}

# ------------------------------------------------------------
# 稳健的包安装：先批量，失败则逐个重试，最后打印跳过列表
# ------------------------------------------------------------
install_pkgs() {
    local root="$1"; shift
    local -a pkgs=("$@")
    [ ${#pkgs[@]} -eq 0 ] && return 0

    log "安装 ${#pkgs[@]} 个软件包"

    if in_chroot "$root" apt-get install -y --no-install-recommends \
            -o Dpkg::Options::=--force-confold \
            -o Dpkg::Options::=--force-confdef \
            "${pkgs[@]}" 2>&1 | tee -a "$LOGFILE" | tail -n 40; then
        ok "批量安装成功"
        return 0
    fi

    warn "批量安装未完全成功，修复依赖后逐个重试"
    in_chroot "$root" apt-get -f install -y >>"$LOGFILE" 2>&1 || true

    local -a skipped=()
    local p
    for p in "${pkgs[@]}"; do
        if ! in_chroot "$root" apt-get install -y --no-install-recommends \
                -o Dpkg::Options::=--force-confold "$p" >>"$LOGFILE" 2>&1; then
            skipped+=("$p")
        fi
    done
    in_chroot "$root" apt-get -f install -y >>"$LOGFILE" 2>&1 || true

    if [ ${#skipped[@]} -gt 0 ]; then
        warn "以下包在当前源中不可用，已跳过："
        printf '    - %s\n' "${skipped[@]}" >&2
        printf '%s\n' "${skipped[@]}" > "$HERE/build/skipped-packages.txt"
    fi
    return 0
}

# 从 list 文件读取包名（去注释、去空行、去重）
read_pkgs() {
    local f="$1"
    [ -f "$f" ] || return 0
    grep -vE '^[[:space:]]*(#|$)' "$f" | sed 's/[[:space:]]*#.*$//' | tr -d '\r' | awk 'NF' | sort -u
}

# ------------------------------------------------------------
# DNS：保证 chroot 内可解析
# ------------------------------------------------------------
setup_dns() {
    local root="$1"
    mkdir -p "$root/etc"
    if grep -q '127.0.0.53' /etc/resolv.conf 2>/dev/null; then
        printf 'nameserver 223.5.5.5\nnameserver 1.1.1.1\n' > "$root/etc/resolv.conf"
    else
        cp -f /etc/resolv.conf "$root/etc/resolv.conf" 2>/dev/null \
            || printf 'nameserver 223.5.5.5\nnameserver 1.1.1.1\n' > "$root/etc/resolv.conf"
    fi
}

# ------------------------------------------------------------
# 镜像大小人性化
# ------------------------------------------------------------
fmt_size() {
    local p="$1"
    [ -e "$p" ] || { echo "n/a"; return; }
    du -sh --apparent-size "$p" 2>/dev/null | cut -f1 || du -sh "$p" | cut -f1
}
