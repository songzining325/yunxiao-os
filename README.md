# YunxiaoOS

[![License: MIT](https://img.shields.io/badge/license-MIT-blue.svg)](LICENSE)
[![Base: Debian 13 trixie](https://img.shields.io/badge/base-Debian%2013%20trixie-a80030)](https://www.debian.org/)
[![Arch: amd64 | arm64](https://img.shields.io/badge/arch-amd64%20%7C%20arm64-4c8bf5)](#架构对照)
[![Size: ~490 MB](https://img.shields.io/badge/ISO-~490%20MB-2ea44f)](#架构对照)
[![build-iso](https://github.com/songzining325/yunxiao-os/actions/workflows/build-iso.yml/badge.svg)](https://github.com/songzining325/yunxiao-os/actions/workflows/build-iso.yml)

Debian 13 (trixie) 派生的**可引导 Live 发行版**，双架构：`amd64` (x86_64) / `arm64` (aarch64)。
自带硬盘安装器、持久化支持、品牌化引导菜单，一条命令出 ISO。

**[下载预编译镜像](https://github.com/songzining325/yunxiao-os/releases)** — amd64 480 MB / arm64 487 MB，
Live 用户 `yunxiao`，密码为空，`sudo` 免密。

整个发行版由 `debootstrap` + `squashfs` + GRUB 从零拼出，不依赖任何现成发行版镜像或 remaster 工具。

```
├── amd64  →  BIOS + UEFI 双引导，hybrid ISO（可 dd 到 U 盘）
└── arm64  →  UEFI only（BOOTAA64.EFI），无传统 BIOS
```

---

## 实测状态

两个 ISO 均在 **Debian 13 / x86_64 / 4 核 8G 的云主机**上真实构建并启动验证过：

| 项目 | 结果 |
|---|---|
| `amd64` ISO | 481 MB，BIOS + UEFI 双 El Torito 记录（`report_el_torito` 已确认）|
| `arm64` ISO | 487 MB，UEFI El Torito + `BOOTAA64.EFI` |
| amd64 启动 | QEMU 内核直启 → `Welcome to YunxiaoOS 1.0 (qingyun)` → `Reached target Multi-User System` → `yunxiao login:` |
| amd64 登录 | 空密码登录成功，`uid=1000(yunxiao)`，`SUDO_NOPASSWD_OK`，内核 `6.12.118+deb13-amd64` |
| 装机 | `yunxiao-install --disk=/dev/vda --user=tester --pass=*** --yes` → 分区/复制/GRUB 一次通过 |
| 装机后启动 | 仅挂硬盘启动成功，主机名 `yunxiao-test` 生效，`tester` 用密码登录成功 |
| MBR | 首扇区含 GRUB stage1（`GRUB` / `Geom` 字符串）|
| 目标系统 | 内核 + initrd + `/boot/grub` + UUID fstab + `/etc/shadow` 密码哈希均正常 |
| arm64 交叉构建 | qemu-user 两阶段 debootstrap，耗时约 40 分钟（`initramfs` 生成占大头）|

**引导菜单内置串口终端**（`serial --unit=0 --speed=115200`），内核命令行含 `console=tty0 console=ttyS0,115200n8`，
所以无头服务器、IPMI、云主机也能看到启动过程和登录提示；无串口的机器自动跳过，桌面用户无感。

### 成品校验值

```
69305dcd5ad6f1744e56a47d939e023412a7ec1a4ff6e0efa9134d73c5924278  yunxiaoos-1.0-minimal-amd64.iso   481 MB
abdd9b4b1be43e5e0557d15439a62436be678a255e0cbb674d346ecb11c2afe6  yunxiaoos-1.0-minimal-arm64.iso   487 MB
```

### 从构建机取回

构建机上行常被限速（单连接实测 20 KB/s）。用自带的多连接分片脚本搬运，12 路可到 200 KB/s 以上，
拼完自动比对 sha256：

```bash
./scripts/fetch-iso.sh <user@host> amd64 2222 12
./scripts/fetch-iso.sh <user@host> arm64 2222 12
```

---

## 一分钟上手

```bash
# 宿主依赖（Debian/Ubuntu 系）
sudo apt-get install -y debootstrap squashfs-tools xorriso mtools dosfstools \
     grub-common grub-pc-bin grub-efi-amd64-bin rsync

# 两个架构一起出
sudo ./build.sh --arch=all

# 产物
ls -lh out/
#   yunxiaoos-1.0-minimal-amd64.iso
#   yunxiaoos-1.0-minimal-arm64.iso
```

### x86 宿主上编 arm64 的额外一步

Debian 13 的 `grub-efi-arm64-bin` **只有 arm64 架构**，x86 宿主的仓库里没有这个包名，直接 `apt install` 会失败。
它其实是纯数据包（`/usr/lib/grub/arm64-efi/*.mod`），解到宿主就能用：

```bash
curl -fsSLO http://deb.debian.org/debian/pool/main/g/grub2/grub-efi-arm64-bin_2.12-9+deb13u4_arm64.deb
sudo dpkg-deb -x grub-efi-arm64-bin_2.12-9+deb13u4_arm64.deb /
sudo apt-get install -y qemu-user-static binfmt-support
ls /usr/lib/grub/arm64-efi/*.mod | wc -l     # 221
```

`--arch=all` 在 x86 主机上编 arm64 会自动走 `qemu-user-static` 两阶段 debootstrap，
能用但慢（arm64 下 `update-initramfs` 约 10–20 分钟）。有 arm64 机器或 CI runner 会快很多。

---

## 架构对照

| | amd64 | arm64 |
|---|---|---|
| 内核包 | `linux-image-amd64` | `linux-image-arm64` |
| 引导方式 | Legacy BIOS + UEFI | UEFI only |
| 引导文件 | grub-mkrescue 自动生成 | `BOOTAA64.EFI` + FAT EFI 分区镜像 |
| ISO 制作 | `grub-mkrescue` | `grub-mkstandalone` + `xorriso` |
| 安装器引导目标 | `i386-pc` / `x86_64-efi` | `arm64-efi` |
| 典型设备 | PC / 服务器 | 树莓派 4/5(UEFI)、Apple Silicon 虚拟机、ARM 云主机 |

---

## 三种构建方式

### 1. 本机 Linux（最快，推荐）

```bash
sudo ./build.sh                          # amd64 / minimal
sudo ./build.sh --arch=arm64             # 交叉编 arm64
sudo ./build.sh --arch=all --profile=desktop
```

分阶段跑，便于排障：

```bash
sudo ./build.sh preflight
sudo ./build.sh bootstrap --arch=arm64
sudo ./build.sh configure --arch=arm64
sudo ./build.sh squash    --arch=arm64
sudo ./build.sh iso       --arch=arm64
```

### 2. Docker（宿主零依赖）

```bash
# x86 主机出 amd64
docker build -t yunxiao-builder .
docker run --rm --privileged -v "$PWD/out:/src/out" yunxiao-builder ./build.sh --arch=amd64

# 出 arm64（容器整体走 qemu 模拟）
docker buildx build --platform linux/arm64 -t yunxiao-builder-arm64 .
docker run --rm --privileged -v "$PWD/out:/src/out" \
    yunxiao-builder-arm64 ./build.sh --arch=arm64
```

`--privileged` 是必须的：debootstrap 需要 mount、mknod、chroot 权限。

### 3. GitHub Actions（最省事，无需本地环境）

把仓库 push 上去，`build-iso.yml` 会用两个**原生** runner 并行构建：

- `ubuntu-24.04` → amd64
- `ubuntu-24.04-arm` → arm64（原生，不用 qemu，十几分钟出片）

产物在 Actions 页面的 Artifacts 里。打 `v*` tag 会自动建 Release 并附上 ISO。

手动触发：Actions → build-iso → Run workflow → 选 `minimal` 或 `desktop`。

---

## 目录结构

```
yunxiao-os/
├── build.sh                     构建主入口（阶段化 + 双架构）
├── config/
│   ├── build.conf               全部可调参数：版本、源、时区、压缩、变体
│   ├── packages-minimal.list    CLI 基线包（约 450MB）
│   └── packages-desktop.list    Xfce 桌面叠加（约 1.2GB）
├── scripts/
│   └── lib.sh                   日志 / chroot 挂载 / 容错装包
├── overlay/                     直接覆盖到 rootfs 的文件树
│   ├── etc/{motd,issue,profile.d,skel}
│   └── usr/local/
│       ├── bin/yunxiao-info     系统概览
│       ├── bin/yunxiao-install  硬盘安装器
│       └── share/yunxiao/wallpaper.svg
├── iso/boot/grub/grub.cfg       引导菜单（@ISO_LABEL@ 构建时替换）
├── Dockerfile
├── Makefile
└── .github/workflows/build-iso.yml
```

构建中间产物在 `build/rootfs-<arch>` 与 `build/iso-<arch>`，最终 ISO 在 `out/`。

---

## 定制点

改 `config/build.conf`：

| 变量 | 作用 |
|---|---|
| `DISTRO_NAME` / `DISTRO_VERSION` | 发行版名与版本，同时进 `os-release` |
| `DEBIAN_SUITE` | 上游基座，默认 `trixie` |
| `DEBIAN_MIRROR` | 换国内源可写 `https://mirrors.aliyun.com/debian/` |
| `TZ` / `LOCALE` / `KEYMAP` | Live 默认时区、语言、键盘 |
| `LIVE_USER` / `LIVE_USER_PASSWORD` | Live 自动登录用户；密码留空=免密 |
| `SQUASHFS_COMP` | `xz` 体积小 / `zstd` 快 2–3 倍 |
| `PROFILE` | `minimal` 或 `desktop` |

**加软件包**：直接往 `config/packages-minimal.list` 里加一行包名。
若某个包在上游不存在，构建不会崩 —— 会跳过并写入 `build/skipped-packages.txt`。

**换品牌**：改 `overlay/` 下的文件。壁纸是 SVG（`wallpaper.svg`），Xfce 能直接吃。

---

## 包管理

底层是 **dpkg 1.22 + apt 3.0**（Debian 13 派生），基础镜像 372 个包。仓库在
`/etc/apt/sources.list`，四个组件 `main contrib non-free non-free-firmware`。
没有 snap、flatpak、rpm。

另外提供一个 **Termux 风格前端 `pkg`**（`/usr/local/bin/pkg`），命令语法和 Android 上
Termux 的 `pkg` 一致，底层仍调 apt，所以装的是真 Debian 包：

```bash
pkg update && pkg upgrade     # 刷新索引 + 全量升级
pkg install htop nginx git    # 装包（普通用户自动 sudo）
pkg search '^python3-'        # 搜包
pkg show htop                 # 包详情
pkg files openssh-server      # 这个包装了哪些文件
pkg list-installed            # 已装列表
pkg uninstall / purge         # 卸载 / 连配置一起删
pkg clean / autoclean         # 清缓存
```

> **为什么不能直接吃 Termux 的仓库**：Termux 的 `.deb` 是针对 Android **bionic libc**
> 编译的（ABI `aarch64-linux-android`），前缀硬编码为 `/data/data/com.termux/files/usr`，
> 还依赖 `libandroid-support`、`termux-exec` 等 Android 专属包。在 glibc + FHS 的系统上
> 装上去二进制一律起不来。所以这里只复用命令行习惯，不复用仓库。

`apt` / `apt-get` / `apt-cache` / `dpkg` / `dpkg-query` 全部保留，两套用法可混用。

> **版本说明**：`pkg` 前端自源码首次提交起即在 `overlay/usr/local/bin/pkg`，从源码构建的镜像
> 直接内置。仓库 Release 中挂的 1.0 预编译 ISO 早于该脚本合入，如需 `pkg` 请从源码构建。

---

## 写入 U 盘

```bash
# Linux / macOS
sudo dd if=out/yunxiaoos-1.0-minimal-amd64.iso of=/dev/sdX bs=4M status=progress oflag=sync

# Windows
# 用 Rufus（选 DD 模式）或 balenaEtcher，别用 UltraISO
```

**持久化**：在同盘再分一个 `ext4` 分区，卷标设为 `persistence`，根目录放 `persistence.conf`
内容一行 `/ union`，然后引导菜单选 "Live (persistence)"。

---

## 安装到硬盘

Live 里执行：

```bash
sudo yunxiao-install
```

交互式问盘、用户名、密码，然后 GPT 分区（ESP 512M + root 剩余）→ 复制系统 → 装引导 → 完成。
全自动：

```bash
sudo yunxiao-install --disk=/dev/nvme0n1 --user=me --pass='***' --host=mybox --yes
```

改完 hostname / fstab 后会重建 initramfs，UEFI 下同时装 `YunxiaoOS` 和 `removable` 两条引导路径做兜底。

---

## 构建期自检

`configure` 阶段结束前会强制校验两个容易静默出错的点，不通过直接 `die`，不会产出坏镜像：

| 检查 | 失败后果（不检查的话） |
|---|---|
| `sudo` 必须是 `4755 root:root` | Live 里 `sudo` 报 `/etc/sudo.conf is owned by uid 1000`，无法提权，装机器都跑不起来 |
| overlay 复制后 `chown -R root:root` | `cp -a` 会保留源文件属主，Windows/归档导入的工程会把 uid 1000 带进镜像 |

另外目标系统必须显式安装 `grub2-common` —— `grub-pc-bin` / `grub-efi-*-bin` 只提供引导模块，
`grub-install` / `update-grub` 都在 `grub2-common` 里。缺了它，`yunxiao-install` 会在装引导那步
报 `grub-install: 没有那个文件或目录`。`build.sh` 已把它并入各架构的 `ARCH_PKGS`。

---

## 已知限制

- **不支持 Secure Boot 签名**。amd64 的 `grub-efi-amd64-signed` 已装但未签自己的内核，开了 Secure Boot 的机器需要先在固件里关掉，或用 `mokutil` 自行签名。
- **arm64 无 BIOS 引导**。老 ARM 板子（无 UEFI）不支持。
- **安装器不处理 LVM / LUKS / 双系统保留**。需要这些请先手工分区，再用 `--no-partition` 走现有分区。
- **交叉编 arm64 下 `update-initramfs` 可能失败**。脚本会 fallback 到 `mkinitramfs`，仍失败则在 `squash` 阶段明确报错并指向 `build/build.log`。原生 arm64 环境无此问题。
- 默认 `non-free-firmware` 已启用，但极新的无线网卡固件可能仍需手工补 `firmware-*` 包。

---

## 许可

构建脚本 MIT。分发的软件包受各自上游许可约束（Debian 主体为 DFSG 自由软件）。
