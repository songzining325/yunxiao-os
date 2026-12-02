#!/bin/bash
# 在 build/rootfs-amd64 里端到端测试 pkg 前端
set -u
R=/data/workspace/yunxiao-os/build/rootfs-amd64
SRC=/data/workspace/yunxiao-os/overlay/usr/local/bin/pkg

cleanup() {
    for m in dev/pts dev proc sys; do
        if mountpoint -q "$R/$m"; then umount -R "$R/$m" 2>/dev/null || true; fi
    done
}
trap cleanup EXIT

mountpoint -q "$R/proc"     || mount -t proc proc "$R/proc"
mountpoint -q "$R/sys"      || mount -t sysfs sys "$R/sys"
mountpoint -q "$R/dev"      || mount --bind /dev "$R/dev"
mountpoint -q "$R/dev/pts"  || mount --bind /dev/pts "$R/dev/pts"

[ -f "$R/etc/resolv.conf" ] || cp /etc/resolv.conf "$R/etc/resolv.conf"

cp "$SRC" "$R/usr/local/bin/pkg"
chmod 755 "$R/usr/local/bin/pkg"

run() { echo; echo "########## $* ##########"; chroot "$R" "$@"; echo "[exit=$?]"; }

echo "===== 环境 ====="
chroot "$R" /bin/bash -c 'grep PRETTY /etc/os-release; dpkg -l | tail -n +6 | wc -l; ls /var/lib/apt/lists | wc -l'

run pkg --version
run pkg list-installed
echo "--- 上面行数（含表头） ---"

echo; echo "########## pkg install -y htop ##########"
chroot "$R" /bin/bash -c 'export DEBIAN_FRONTEND=noninteractive; pkg install -y htop' 2>&1 | tail -8
echo "[exit=$?]"

run /usr/bin/htop --version
run pkg files htop
run pkg search '^htop$'
run pkg show htop

echo; echo "########## 非 root + sudo 路径（用户 yunxiao）##########"
chroot "$R" /bin/bash -c 'id yunxiao; export DEBIAN_FRONTEND=noninteractive; su - yunxiao -c "pkg install -y cowsay" 2>&1 | tail -6'
echo "[exit=$?]"
run /usr/games/cowsay -t test

echo; echo "########## pkg uninstall / purge ##########"
chroot "$R" /bin/bash -c 'export DEBIAN_FRONTEND=noninteractive; pkg purge -y cowsay htop' 2>&1 | tail -4
run /bin/bash -c 'command -v htop || echo HTOP_GONE'

echo; echo "########## pkg autoclean ##########"
run pkg autoclean

echo; echo "===== ALL DONE ====="
