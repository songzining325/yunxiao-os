#!/usr/bin/env bash
# ============================================================
#  YunxiaoOS 1.0 — 发行版构建入口（多架构）
#
#  用法:
#     sudo ./build.sh                        # 默认 amd64 / minimal
#     sudo ./build.sh --arch=arm64           # 只编 arm64
#     sudo ./build.sh --arch=all             # amd64 + arm64 全出
#     sudo ./build.sh --arch=all --profile=desktop
#     sudo ./build.sh bootstrap --arch=arm64 # 只跑某一阶段
#     sudo ./build.sh clean                  # 清理 build/ 与 out/
#
#  阶段: preflight | bootstrap | configure | squash | iso | all
#  必须在 Linux 上运行（Debian/Ubuntu/WSL2/Docker/arm64 原生均可）。
#
#  架构说明:
#     amd64  — 双引导（BIOS El Torito + UEFI），grub-mkrescue 生成
#     arm64  — UEFI only（BOOTAA64.EFI + EFI 分区镜像），无传统 BIOS
#     跨架构  — x86 主机编 arm64 时自动走 qemu-user-static 两阶段 debootstrap
# ============================================================
set -Eeuo pipefail

HERE="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
# shellcheck source=config/build.conf
source "$HERE/config/build.conf"
# shellcheck source=scripts/lib.sh
source "$HERE/scripts/lib.sh"

BUILD="$HERE/build"
OUTDIR="$HERE/out"
mkdir -p "$BUILD" "$OUTDIR"
LOGFILE="$BUILD/build.log"
: > "$LOGFILE"

FORCE=0
ROOT=""
ISODIR=""
ARCH=""
ISO_NAME=""
KERNEL_PKG=""
HEADERS_PKG=""
ARCH_PKGS=()
ARCHS_TO_BUILD=()

# ---- 退出清理：任何路径都保证 bind mount 不泄漏 ----
cleanup() {
    local rc=$?
    trap - EXIT INT TERM
    [ -n "$ROOT" ] && chroot_umount "$ROOT"
    if [ "$rc" -ne 0 ]; then
        printf '\n%sfailed%s 退出码 %s，日志：%s\n' "$C_R" "$C_0" "$rc" "$LOGFILE" >&2
    fi
    exit "$rc"
}
trap 'cleanup' EXIT
trap 'exit 130' INT TERM

# ------------------------------------------------------------
usage() {
    cat <<EOF
YunxiaoOS multi-arch builder

  sudo ./build.sh [stage] [选项]

stage:
  all          全流程（默认）
  preflight    仅检查宿主机依赖
  bootstrap    拉取基础系统
  configure    chroot 内安装软件包 + 品牌化
  squash       生成 filesystem.squashfs
  iso          生成最终 ISO
  clean        删除 build/ 与 out/

选项:
  --arch=amd64|arm64|all      目标架构（默认 $ARCH；all = 两个都编）
  --profile=minimal|desktop   变体（默认 $PROFILE）
  --jobs=N                    并行度（默认自动）
  --force                     忽略已有 rootfs，强制重建
  -h, --help                  显示本帮助

跨架构依赖（x86 主机编 arm64 时需要）:
  sudo apt-get install -y qemu-user-static binfmt-support grub-efi-arm64-bin
EOF
}

# ------------------------------------------------------------
# 架构环境
# ------------------------------------------------------------
host_arch() {
    case "$(uname -m)" in
        x86_64|amd64)  echo amd64 ;;
        aarch64|arm64) echo arm64 ;;
        *)             uname -m ;;
    esac
}

qemu_name_for() {
    case "$1" in
        arm64) echo aarch64 ;;
        amd64) echo x86_64 ;;
        *)     echo "$1" ;;
    esac
}

setup_arch() {
    ARCH="$1"
    KERNEL_PKG="linux-image-${ARCH}"
    HEADERS_PKG="linux-headers-${ARCH}"
    ROOT="$BUILD/rootfs-${ARCH}"
    ISODIR="$BUILD/iso-${ARCH}"
    ISO_NAME="yunxiaoos-${DISTRO_VERSION}-${PROFILE}-${ARCH}.iso"

    # squashfs 压缩参数按架构选 BCJ 过滤器：x86 BCJ 只对 x86 指令流有意义，
    # 打到 aarch64 上没收益还可能踩到构建器差异，所以 arm64 不加 BCJ。
    case "$ARCH" in
        amd64) SQUASHFS_OPTS="-b 512K -comp xz -Xbcj x86" ;;
        arm64) SQUASHFS_OPTS="-b 512K -comp xz" ;;
    esac

    # 架构相关的引导 / 固件包（在 target rootfs 内安装，走 target 架构）
    # grub2-common 必须显式带上：它才是 grub-install / update-grub / grub-mkconfig
    # 的提供者，grub-*-bin 只含引导模块。缺了它，yunxiao-install 会报
    # “grub-install: 没有那个文件或目录”。
    case "$ARCH" in
        amd64) ARCH_PKGS=(grub2-common grub-pc-bin grub-efi-amd64-bin) ;;
        arm64) ARCH_PKGS=(grub2-common grub-efi-arm64-bin) ;;
        *)     die "不支持的架构: $ARCH" ;;
    esac
}

# ------------------------------------------------------------
do_preflight() {
    step "阶段 1/5  宿主环境检查"
    local missing=()
    for c in debootstrap mksquashfs grub-mkrescue xorriso rsync gzip awk sed mmd; do
        have "$c" || missing+=("$c")
    done
    have mformat || missing+=("mtools")

    if [ ${#missing[@]} -gt 0 ]; then
        warn "缺少构建依赖: ${missing[*]}"
        cat <<'EOF'

  Debian / Ubuntu 上执行：
    sudo apt-get install -y debootstrap squashfs-tools xorriso mtools \
         grub-pc-bin grub-efi-amd64-bin grub-common rsync dosfstools

  需要交叉编 arm64 时再补：
    sudo apt-get install -y qemu-user-static binfmt-support grub-efi-arm64-bin

  或直接用工程自带容器（环境完全可控）：
    docker build -t yunxiao-builder .
    docker run --rm --privileged -v "$PWD/out:/src/out" yunxiao-builder

EOF
        die "依赖不全，终止"
    fi

    [ "$(uname -s)" = "Linux" ] || die "必须在 Linux 内核环境构建（当前: $(uname -s)）"

    local ha; ha="$(host_arch)"
    ok "宿主: Linux $(uname -m)  →  架构标识 ${ha}, $(nproc) 核"
    ok "基础套件: Debian ${DEBIAN_SUITE}"
    ok "变体: ${PROFILE}"
    ok "目标架构: ${ARCHS_TO_BUILD[*]}"

    # 交叉构建能力检查
    local a
    for a in "${ARCHS_TO_BUILD[@]}"; do
        if [ "$a" != "$ha" ]; then
            local q="/usr/bin/qemu-$(qemu_name_for "$a")-static"
            [ -x "$q" ] || die "编译 ${a} 需要 ${q}（apt install qemu-user-static）"
            ok "交叉工具链 ${a}: $q"
        fi
    done
}

# ------------------------------------------------------------
do_bootstrap() {
    step "阶段 2/5  debootstrap 基础系统 [${ARCH}]"
    local ha; ha="$(host_arch)"

    if [ -f "$ROOT/etc/debian_version" ] && [ "$FORCE" -eq 0 ]; then
        ok "rootfs 已存在（${ARCH}），跳过（--force 强制重建）"
        return 0
    fi
    rm -rf "$ROOT"; mkdir -p "$ROOT"

    if [ "$ARCH" = "$ha" ]; then
        # ---------- 原生构建 ----------
        log "原生 debootstrap ${DEBIAN_SUITE}/${ARCH}"
        debootstrap \
            --arch="$ARCH" \
            --variant=minbase \
            --components=main,contrib,non-free,non-free-firmware \
            --include=apt,ca-certificates,systemd-sysv,locales,tzdata,initramfs-tools \
            "$DEBIAN_SUITE" "$ROOT" "$DEBIAN_MIRROR" 2>&1 | tee -a "$LOGFILE" | tail -n 25
    else
        # ---------- 交叉构建：两阶段 + qemu-user-static ----------
        local qemu_bin; qemu_bin="/usr/bin/qemu-$(qemu_name_for "$ARCH")-static"
        log "交叉 debootstrap ${DEBIAN_SUITE}/${ARCH}（host=${ha}, qemu=$(basename "$qemu_bin")）"

        debootstrap --foreign --arch="$ARCH" --variant=minbase \
            --components=main,contrib,non-free,non-free-firmware \
            "$DEBIAN_SUITE" "$ROOT" "$DEBIAN_MIRROR" 2>&1 | tee -a "$LOGFILE" | tail -n 20

        cp -f "$qemu_bin" "$ROOT/usr/bin/"
        log "second-stage（qemu 模拟，较慢）"
        in_chroot "$ROOT" /debootstrap/debootstrap --second-stage 2>&1 \
            | tee -a "$LOGFILE" | tail -n 25
        ok "second-stage 完成"
    fi

    # ---- apt 源 ----
    cat > "$ROOT/etc/apt/sources.list" <<EOF
deb ${DEBIAN_MIRROR} ${DEBIAN_SUITE} main contrib non-free non-free-firmware
deb ${DEBIAN_MIRROR} ${DEBIAN_SUITE}-updates main contrib non-free non-free-firmware
deb ${DEBIAN_SECURITY} ${SECURITY_SUITE} main contrib non-free non-free-firmware
EOF

    mkdir -p "$ROOT/etc/apt/apt.conf.d"
    cat > "$ROOT/etc/apt/apt.conf.d/99yunxiao" <<'EOF'
APT::Install-Recommends "false";
APT::Install-Suggests "false";
Acquire::Retries "5";
Acquire::http::Pipeline-Depth "0";
Dpkg::Options { "--force-confdef"; "--force-confold"; };
EOF

    # dpkg 在 chroot 内不自动起服务
    cat > "$ROOT/usr/sbin/policy-rc.d" <<'EOF'
#!/bin/sh
exit 101
EOF
    chmod 0755 "$ROOT/usr/sbin/policy-rc.d"

    ok "基础系统就位 [${ARCH}]: $(fmt_size "$ROOT")"
}

# ------------------------------------------------------------
do_configure() {
    step "阶段 3/5  chroot 内配置 [${ARCH}]"
    [ -d "$ROOT/etc" ] || die "rootfs 不存在，先跑 bootstrap"

    chroot_mount "$ROOT"
    setup_dns "$ROOT"
    # 交叉环境：qemu 可能在 apt 清理时被删，确保还在
    if [ "$ARCH" != "$(host_arch)" ] && [ ! -x "$ROOT/usr/bin/qemu-$(qemu_name_for "$ARCH")-static" ]; then
        cp -f "/usr/bin/qemu-$(qemu_name_for "$ARCH")-static" "$ROOT/usr/bin/"
    fi

    log "apt-get update"
    in_chroot "$ROOT" apt-get update 2>&1 | tee -a "$LOGFILE" | tail -n 5

    # ---- debconf 预置 ----
    in_chroot "$ROOT" bash -c "debconf-set-selections <<SEL
keyboard-configuration keyboard-configuration/layoutcode select ${KEYMAP}
keyboard-configuration keyboard-configuration/xkb-keymap select ${KEYMAP}
console-setup console-setup/charmap47 select UTF-8
locales locales/default_environment_locale select ${LOCALE}
locales locales/locales_to_be_generated multiselect ${LOCALE} UTF-8
tzdata tzdata/Areas select Asia
tzdata tzdata/Zones/Asia select Shanghai
grub-pc grub-pc/install_devices multiselect
grub-efi-amd64 grub-efi/install_devices multiselect
SEL" || warn "debconf 预置部分失败（不致命）"

    # ---- 内核 + live 基础设施 ----
    log "安装内核 ${KERNEL_PKG} 与 live 运行时"
    install_pkgs "$ROOT" "$KERNEL_PKG" live-boot live-config live-config-systemd

    # ---- 架构引导包 ----
    install_pkgs "$ROOT" "${ARCH_PKGS[@]}"

    # ---- minimal 包集 ----
    local -a mpkgs
    mapfile -t mpkgs < <(read_pkgs "$HERE/config/packages-minimal.list")
    install_pkgs "$ROOT" "${mpkgs[@]}"

    # ---- desktop 包集 ----
    if [ "$PROFILE" = "desktop" ]; then
        local -a dpkgs
        mapfile -t dpkgs < <(read_pkgs "$HERE/config/packages-desktop.list")
        install_pkgs "$ROOT" "${dpkgs[@]}"
    fi

    # ---- 品牌 overlay ----
    log "应用 YunxiaoOS 品牌 overlay"
    [ -d "$HERE/overlay" ] && cp -a "$HERE/overlay/." "$ROOT/"
    # cp -a 会保留源文件属主；Windows/归档导入的工程往往属主不是 root，
    # 直接带进镜像会导致 sudo 报 “/etc/sudo.conf is owned by uid 1000”。
    chown -R root:root "$ROOT/etc" 2>/dev/null || true
    chown -R root:root "$ROOT/usr/local" 2>/dev/null || true

    # Windows / 归档导入的源文件往往丢失执行位，这里强制修正
    chmod 0755 "$ROOT/usr/local/bin/"* 2>/dev/null || true
    chmod 0644 "$ROOT/etc/profile.d/"*.sh 2>/dev/null || true
    chmod 0644 "$ROOT/etc/motd" "$ROOT/etc/issue" "$ROOT/etc/issue.net" 2>/dev/null || true
    chmod -R a+rX "$ROOT/usr/local/share/yunxiao" 2>/dev/null || true

    cat > "$ROOT/etc/os-release" <<EOF
PRETTY_NAME="${DISTRO_PRETTY} (${DISTRO_CODENAME})"
NAME="${DISTRO_NAME}"
VERSION_ID="${DISTRO_VERSION}"
VERSION="${DISTRO_VERSION} (${DISTRO_CODENAME})"
VERSION_CODENAME="${DISTRO_CODENAME}"
ID=${DISTRO_ID}
ID_LIKE=debian
HOME_URL="${DISTRO_HOMEPAGE}"
SUPPORT_URL="${DISTRO_HOMEPAGE}"
BUG_REPORT_URL="${DISTRO_HOMEPAGE}"
DEBIAN_CODENAME=${DEBIAN_SUITE}
ARCH="${ARCH}"
EOF
    cat > "$ROOT/etc/lsb-release" <<EOF
DISTRIB_ID=${DISTRO_NAME}
DISTRIB_RELEASE=${DISTRO_VERSION}
DISTRIB_CODENAME=${DISTRO_CODENAME}
DISTRIB_DESCRIPTION="${DISTRO_PRETTY} ${ARCH}"
EOF

    # ---- 主机名 / hosts ----
    echo "$LIVE_HOSTNAME" > "$ROOT/etc/hostname"
    cat > "$ROOT/etc/hosts" <<EOF
127.0.0.1   localhost
127.0.1.1   ${LIVE_HOSTNAME}
::1         localhost ip6-localhost ip6-loopback
ff02::1     ip6-allnodes
ff02::2     ip6-allrouters
EOF

    # ---- 时区 / 键盘 / locale ----
    ln -sfn "/usr/share/zoneinfo/${TZ}" "$ROOT/etc/localtime"
    echo "$TZ" > "$ROOT/etc/timezone"
    if [ -f "$ROOT/etc/locale.gen" ]; then
        sed -i "s/^#[[:space:]]*\(${LOCALE}[[:space:]]*UTF-8\)/\1/" "$ROOT/etc/locale.gen"
        sed -i "s/^#[[:space:]]*\(en_US[[:space:]]*UTF-8\)/\1/" "$ROOT/etc/locale.gen"
        in_chroot "$ROOT" locale-gen >>"$LOGFILE" 2>&1 || warn "locale-gen 失败"
    fi
    printf 'LANG=%s\nLC_ALL=%s\n' "$LOCALE" "$LOCALE" > "$ROOT/etc/default/locale"

    # ---- live 用户 ----
    log "创建 live 用户 ${LIVE_USER}"
    if ! in_chroot "$ROOT" id "$LIVE_USER" >/dev/null 2>&1; then
        in_chroot "$ROOT" useradd -m -s /bin/bash -c "Yunxiao Live User" \
            -G sudo,audio,video,plugdev,netdev,cdrom "$LIVE_USER" 2>/dev/null \
            || in_chroot "$ROOT" useradd -m -s /bin/bash "$LIVE_USER"
        if [ -n "${LIVE_USER_PASSWORD:-}" ]; then
            in_chroot "$ROOT" bash -c "echo '${LIVE_USER}:${LIVE_USER_PASSWORD}' | chpasswd"
        else
            in_chroot "$ROOT" passwd -d "$LIVE_USER" >/dev/null 2>&1 || true
        fi
    fi
    mkdir -p "$ROOT/etc/sudoers.d"
    printf '%s ALL=(ALL) NOPASSWD:ALL\n' "$LIVE_USER" > "$ROOT/etc/sudoers.d/90-yunxiao"
    chmod 0440 "$ROOT/etc/sudoers.d/90-yunxiao"
    in_chroot "$ROOT" passwd -l root >/dev/null 2>&1 || true

    # ---- live-config ----
    mkdir -p "$ROOT/etc/live/config.conf.d"
    cat > "$ROOT/etc/live/config.conf.d/10-yunxiao.conf" <<EOF
LIVE_HOSTNAME="${LIVE_HOSTNAME}"
LIVE_USERNAME="${LIVE_USER}"
LIVE_USER_FULLNAME="Yunxiao Live User"
LIVE_USER_DEFAULT_GROUPS="audio cdrom dip floppy video plugdev netdev powerdev scanner bluetooth sudo"
LIVE_LOCALES="${LOCALE}"
LIVE_TIMEZONE="${TZ}"
LIVE_KEYBOARD_LAYOUTS="${KEYMAP}"
LIVE_NETWORK_MANAGER="NetworkManager"
EOF

    # ---- 服务 ----
    log "启用基础服务"
    for svc in NetworkManager ssh chrony; do
        in_chroot "$ROOT" systemctl enable "$svc" >>"$LOGFILE" 2>&1 \
            || warn "enable $svc 失败（live 下可能非必需）"
    done

    if [ "$PROFILE" = "desktop" ]; then
        mkdir -p "$ROOT/etc/lightdm/lightdm.conf.d"
        cat > "$ROOT/etc/lightdm/lightdm.conf.d/50-yunxiao.conf" <<EOF
[Seat:*]
autologin-user=${LIVE_USER}
autologin-user-timeout=0
user-session=xfce
greeter-session=lightdm-gtk-greeter
EOF
        in_chroot "$ROOT" systemctl enable lightdm >>"$LOGFILE" 2>&1 || warn "enable lightdm 失败"
        in_chroot "$ROOT" systemctl set-default graphical.target >>"$LOGFILE" 2>&1 || true
    else
        in_chroot "$ROOT" systemctl set-default multi-user.target >>"$LOGFILE" 2>&1 || true
    fi

    # ---- 清理 ----
    log "清理 apt 缓存"
    in_chroot "$ROOT" bash -c '
        apt-get clean
        rm -rf /var/lib/apt/lists/* /tmp/* /var/tmp/*
        : > /etc/machine-id
    ' >>"$LOGFILE" 2>&1 || true

    rm -f "$ROOT/usr/sbin/policy-rc.d"

    # ---- initramfs ----
    log "重建 initramfs（live-boot 需要）"
    if ! in_chroot "$ROOT" update-initramfs -u -k all >>"$LOGFILE" 2>&1; then
        warn "update-initramfs 失败，尝试 mkinitramfs 直出"
        local kver
        kver="$(ls "$ROOT"/boot/vmlinuz-* 2>/dev/null | sed 's#.*/vmlinuz-##' | sort -V | tail -n1)"
        [ -n "$kver" ] && in_chroot "$ROOT" mkinitramfs -o "/boot/initrd.img-$kver" "$kver" \
            >>"$LOGFILE" 2>&1 || warn "initramfs 仍未生成，检查日志"
    fi

    # 交叉构建时移除 qemu 二进制，避免混入发行版
    rm -f "$ROOT"/usr/bin/qemu-*-static 2>/dev/null || true

    # 安全位自检：sudo 必须是 root 拥有且带 setuid，否则 live 下无法提权
    if [ -e "$ROOT/usr/bin/sudo" ]; then
        local sudo_owner sudo_mode
        sudo_owner="$(stat -c %u "$ROOT/usr/bin/sudo")"
        sudo_mode="$(stat -c %a "$ROOT/usr/bin/sudo")"
        case "$sudo_mode" in
            4???) ;;
            *) die "sudo 缺少 setuid 位（当前 ${sudo_mode}），镜像不可用" ;;
        esac
        [ "$sudo_owner" = "0" ] || die "sudo 属主不是 root（uid ${sudo_owner}）"
        ok "安全位检查通过：sudo ${sudo_mode} root:root"
    fi

    echo "${DISTRO_PRETTY} ${ARCH} build $(date -u +%Y-%m-%dT%H:%M:%SZ) profile=${PROFILE}" \
        > "$ROOT/etc/yunxiao-build"

    chroot_umount "$ROOT"
    ok "配置完成 [${ARCH}]，rootfs: $(fmt_size "$ROOT")"
}

# ------------------------------------------------------------
do_squash() {
    step "阶段 4/5  生成 squashfs [${ARCH}]"
    chroot_umount "$ROOT"
    [ -f "$ROOT/etc/os-release" ] || die "rootfs 不完整"

    rm -rf "$ISODIR"
    mkdir -p "$ISODIR/live" "$ISODIR/boot/grub" "$ISODIR/EFI/BOOT"

    log "复制内核与 initramfs"
    local kver vmlinuz initrd
    kver="$(ls "$ROOT"/boot/vmlinuz-* 2>/dev/null | sed 's#.*/vmlinuz-##' | sort -V | tail -n1)"
    [ -n "$kver" ] || die "rootfs 里没有内核（${KERNEL_PKG} 安装失败？）"
    vmlinuz="$ROOT/boot/vmlinuz-$kver"
    initrd="$ROOT/boot/initrd.img-$kver"
    [ -f "$vmlinuz" ] || die "缺少 $vmlinuz"
    [ -f "$initrd" ]  || die "缺少 $initrd（initramfs 生成失败）"
    cp -f "$vmlinuz" "$ISODIR/live/vmlinuz"
    cp -f "$initrd"  "$ISODIR/live/initrd.img"
    ok "内核 $(basename "$vmlinuz") / initrd $(du -h "$initrd" | cut -f1)"

    log "mksquashfs（压缩 ${SQUASHFS_COMP}，这一步最慢）"
    local sq="$ISODIR/live/filesystem.squashfs"
    local -a excl=(-wildcards -e 'proc/*' 'sys/*' 'dev/*' 'run/*' 'tmp/*' 'var/cache/apt/*')
    if [ "$SQUASHFS_COMP" = "xz" ]; then
        mksquashfs "$ROOT" "$sq" $SQUASHFS_OPTS -noappend -no-progress "${excl[@]}"
    else
        mksquashfs "$ROOT" "$sq" -b 512K -comp zstd -noappend -no-progress "${excl[@]}"
    fi
    [ -f "$sq" ] || die "squashfs 生成失败"
    ok "filesystem.squashfs: $(du -h "$sq" | cut -f1)"

    # ---- 完整性校验：挂载后全量读取，强制解压每一个数据块 ----
    # 只检查文件大小是查不出块级损坏的（并发写 / 磁盘写满都会留下“大小正常但内容坏”的镜像，
    # 表现为目标机启动时报 SQUASHFS error: xz decompression failed，init 直接死掉）。
    log "校验 squashfs 完整性（全量读取）"
    local chk="$BUILD/squash-check-${ARCH}"
    rm -rf "$chk"; mkdir -p "$chk"
    if mount -o loop,ro "$sq" "$chk" 2>>"$LOGFILE"; then
        if tar -cf /dev/null -C "$chk" . 2>>"$LOGFILE"; then
            ok "squashfs 全量读取校验通过"
        else
            umount "$chk" 2>/dev/null || true
            rm -rf "$chk"
            die "squashfs 数据损坏（全量读取失败），详见 $LOGFILE"
        fi
        umount "$chk" 2>/dev/null || true
    else
        warn "loop 挂载不可用，跳过 squashfs 全量校验"
    fi
    rm -rf "$chk"

    mkdir -p "$ISODIR/.disk"
    printf '%s %s - Release %s (%s)\n' \
        "$DISTRO_PRETTY" "$ARCH" "$ARCH" "$(date -u +%Y%m%d)" > "$ISODIR/.disk/info"
    printf 'full_cd/single\n' > "$ISODIR/.disk/cat"

    cp -f "$HERE/iso/boot/grub/grub.cfg" "$ISODIR/boot/grub/grub.cfg"
    # 把卷标注入引导菜单，保证 search --label 能定位到光盘
    sed -i "s/@ISO_LABEL@/${ISO_LABEL}/g" "$ISODIR/boot/grub/grub.cfg"
    ok "ISO 树准备完成 [${ARCH}]"
}

# ------------------------------------------------------------
# amd64: grub-mkrescue 生成 BIOS+UEFI 双引导 hybrid ISO
# ------------------------------------------------------------
iso_amd64() {
    local iso="$OUTDIR/$ISO_NAME"
    log "grub-mkrescue（BIOS + UEFI 双引导） -> $iso"
    if ! grub-mkrescue -o "$iso" "$ISODIR" -- -volid "$ISO_LABEL" 2>&1 \
            | tee -a "$LOGFILE" | tail -n 20; then
        die "grub-mkrescue 失败，检查 grub-pc-bin / grub-efi-amd64-bin / mtools"
    fi
    [ -s "$iso" ] || die "ISO 未生成"
}

# ------------------------------------------------------------
# arm64: 无传统 BIOS，手工构造 UEFI 引导
#   1. grub-mkstandalone 生成 BOOTAA64.EFI（内嵌 grub.cfg）
#   2. 建 FAT16 EFI 分区镜像
#   3. xorriso 以 El Torito EFI 入口打包
# ------------------------------------------------------------
iso_arm64() {
    local iso="$OUTDIR/$ISO_NAME"
    local efi="$ISODIR/EFI/BOOT/BOOTAA64.EFI"
    local efimg="$ISODIR/boot/efi.img"

    # 校验宿主是否有 arm64-efi 模块
    if [ ! -d /usr/lib/grub/arm64-efi ]; then
        die "缺少 /usr/lib/grub/arm64-efi（apt install grub-efi-arm64-bin）"
    fi

    log "生成 arm64 EFI 引导程序 BOOTAA64.EFI"
    rm -f "$efi"
    grub-mkstandalone \
        --format=arm64-efi \
        --output="$efi" \
        --modules="part_gpt part_msdos iso9660 fat ext2 normal linux configfile search search_label search_fs_uuid boot all_video gfxterm font test echo sleep cpio" \
        "boot/grub/grub.cfg=$ISODIR/boot/grub/grub.cfg" \
        2>&1 | tee -a "$LOGFILE" | tail -n 10
    [ -s "$efi" ] || die "BOOTAA64.EFI 生成失败"

    log "构造 EFI 系统分区镜像"
    rm -f "$efimg"
    dd if=/dev/zero of="$efimg" bs=1M count=24 status=none
    mkfs.vfat -F 16 -n YUNXIAO "$efimg" >/dev/null
    mmd -i "$efimg" ::/EFI ::/EFI/BOOT
    mcopy -i "$efimg" "$efi" ::/EFI/BOOT/BOOTAA64.EFI

    log "xorriso 打包 UEFI-only ISO -> $iso"
    rm -f "$iso"
    xorriso -as mkisofs \
        -o "$iso" \
        -V "$ISO_LABEL" \
        -joliet -rock -iso-level 3 \
        -e boot/efi.img -no-emul-boot \
        "$ISODIR" 2>&1 | tee -a "$LOGFILE" | tail -n 15
    [ -s "$iso" ] || die "arm64 ISO 生成失败"
}

# ------------------------------------------------------------
do_iso() {
    step "阶段 5/5  生成可引导 ISO [${ARCH}]"
    [ -f "$ISODIR/live/filesystem.squashfs" ] || die "缺少 squashfs，先跑 squash"

    case "$ARCH" in
        amd64) iso_amd64 ;;
        arm64) iso_arm64 ;;
        *)     die "未知架构 $ARCH" ;;
    esac

    local iso="$OUTDIR/$ISO_NAME"
    ( cd "$OUTDIR" && sha256sum "$ISO_NAME" > "$ISO_NAME.sha256" )

    local size sha
    size="$(du -h "$iso" | cut -f1)"
    sha="$(cut -d' ' -f1 "$OUTDIR/$ISO_NAME.sha256")"

    printf '\n  %-10s %s\n' "架构"   "$ARCH"
    printf '  %-10s %s\n'   "ISO"    "$iso"
    printf '  %-10s %s\n'   "大小"   "$size"
    printf '  %-10s %s\n'   "引导"   "$([ "$ARCH" = amd64 ] && echo 'BIOS + UEFI' || echo 'UEFI only')"
    printf '  %-10s %s\n'   "变体"   "$PROFILE"
    printf '  %-10s %s\n'   "SHA256" "$sha"
    ok "完成 [${ARCH}]"
}

# ------------------------------------------------------------
do_clean() {
    step "清理"
    for a in $(ls -d "$BUILD"/rootfs-* 2>/dev/null); do chroot_umount "$a" || true; done
    rm -rf "$BUILD" "$OUTDIR"
    mkdir -p "$BUILD" "$OUTDIR"
    ok "已清空 build/ 与 out/"
}

# ------------------------------------------------------------
run_for_arch() {
    case "$1" in
        all)       do_bootstrap; do_configure; do_squash; do_iso ;;
        bootstrap) do_bootstrap ;;
        configure) do_bootstrap; do_configure ;;
        squash)    do_configure; do_squash ;;
        iso)       do_squash; do_iso ;;
    esac
}

# ------------------------------------------------------------
#  main
# ------------------------------------------------------------
STAGE="all"
ARCH_ARG=""

for arg in "$@"; do
    case "$arg" in
        --arch=*)    ARCH_ARG="${arg#*=}" ;;
        --profile=*) PROFILE="${arg#*=}" ;;
        --jobs=*)    JOBS="${arg#*=}" ;;
        --force)     FORCE=1 ;;
        -h|--help)   usage; exit 0 ;;
        -*)          die "未知选项: $arg（-h 查看帮助）" ;;
        *)           STAGE="$arg" ;;
    esac
done

case "$PROFILE" in
    minimal|desktop) ;;
    *) die "未知 profile: $PROFILE（minimal|desktop）" ;;
esac

# 架构解析
if [ -z "$ARCH_ARG" ]; then
    ARCHS_TO_BUILD=("$ARCH")
elif [ "$ARCH_ARG" = "all" ]; then
    # shellcheck disable=SC2206
    ARCHS_TO_BUILD=($SUPPORTED_ARCHS)
else
    case " $SUPPORTED_ARCHS " in
        *" $ARCH_ARG "*) ARCHS_TO_BUILD=("$ARCH_ARG") ;;
        *) die "不支持的架构: $ARCH_ARG（可选: $SUPPORTED_ARCHS all）" ;;
    esac
fi

if [ "$JOBS" -gt 0 ] 2>/dev/null; then
    export MAKEFLAGS="-j${JOBS}"
fi

printf '%s\n' "============================================================"
printf ' %s  builder\n' "$DISTRO_PRETTY"
printf ' 变体 %s | 架构 %s | %s\n' "$PROFILE" "${ARCHS_TO_BUILD[*]}" "$(date '+%F %T')"
printf '%s\n' "============================================================"

if [ "$STAGE" = "clean" ]; then
    do_clean
    exit 0
fi

do_preflight

for a in "${ARCHS_TO_BUILD[@]}"; do
    case "$STAGE" in
        all|bootstrap|configure|squash|iso) ;;
        preflight) break ;;
        *) usage; die "未知阶段: $STAGE" ;;
    esac
    setup_arch "$a"
    printf '\n%s──────  目标 %s  ──────%s\n' "$C_D" "$a" "$C_0"
    run_for_arch "$STAGE"
done

step "全部完成"
ls -lh "$OUTDIR"/*.iso 2>/dev/null || warn "out/ 下没有 ISO"
