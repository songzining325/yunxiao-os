#!/usr/bin/env python3
"""在 QEMU 中启动 YunxiaoOS Live，端到端验证 Termux 风格 pkg 前端。

用法：ARCH=amd64 python3 pkgtest.py
"""
import os
import sys

import pexpect

ARCH = os.environ.get('ARCH', 'amd64')
BASE = f'/data/workspace/yunxiao-os/build/iso-{ARCH}/live'
ISO = f'/data/workspace/yunxiao-os/out/yunxiaoos-1.0-minimal-{ARCH}.iso'
LOG = f'/data/workspace/pkgtest-{ARCH}.log'


def main():
    cmd = ' '.join([
        'qemu-system-x86_64 -m 2048 -smp 2 -display none -no-reboot -serial stdio',
        f'-kernel {BASE}/vmlinuz',
        f'-initrd {BASE}/initrd.img',
        '-append "boot=live components console=ttyS0 loglevel=3"',
        f'-cdrom {ISO}',
    ])

    child = pexpect.spawn('/bin/bash', ['-c', cmd], timeout=300,
                          encoding='utf-8', codec_errors='replace')
    logf = open(LOG, 'w', encoding='utf-8', errors='replace')
    child.logfile = logf
    child.logfile_read = logf
    cmds = []

    def run(c, t=90):
        cmds.append(c)
        child.sendline(c)
        child.expect(r'[\$#] $', timeout=t)

    try:
        child.expect('yunxiao login:', timeout=420)
        print('>>> 到达登录提示')
        child.sendline('yunxiao')
        if child.expect(['Password:', r'[\$#] $'], timeout=30) == 0:
            child.sendline('')
            child.expect(r'[\$#] $', timeout=60)
        print('>>> 登录成功')

        run('export PATH=/usr/local/bin:$PATH; type -a pkg || echo PKG_MISSING')
        run('ls -l /usr/local/bin/pkg')
        run('pkg --version')
        run('pkg help | head -6')
        run('pkg list-installed 2>/dev/null | wc -l')
        run('pkg search \'^cowsay$\'')
        run('pkg show cowsay 2>/dev/null | head -4')
        run('pkg files openssh-server | head -3')

        # 网络（pkg install 依赖）
        run('ip -4 -br addr show | grep -v LOOPBACK || echo NO_IP')
        run('timeout 20 ping -c1 -W3 deb.debian.org >/dev/null 2>&1 && echo NET_OK || echo NET_FAIL', t=40)

        # 真实安装（索引为空时会自动先 update）
        print('>>> 安装 cowsay（会自动刷新索引，最长等 8 分钟）')
        run('pkg install -y cowsay', t=480)
        run('dpkg -l cowsay | tail -1')
        run('/usr/games/cowsay pkg-works')
        run('pkg list-installed 2>/dev/null | grep cowsay')

        # 卸载
        run('pkg purge -y cowsay', t=120)
        run('command -v cowsay >/dev/null && echo STILL_THERE || echo PURGED')

        run('echo __PKGTEST_DONE__', t=30)
        print('>>> 全部完成：', '; '.join(cmds[-3:]))

        child.sendline('sudo poweroff')
        child.expect(pexpect.EOF, timeout=120)
        print('>>> 已关机')
        return 0
    except Exception as exc:
        print('FAIL:', repr(exc)[:500])
        print('--- 最后 30 行日志 ---')
        with open(LOG, encoding='utf-8', errors='replace') as f:
            tail = f.readlines()[-30:]
        print(''.join(tail))
        return 1
    finally:
        child.close(force=True)
        logf.close()


if __name__ == '__main__':
    sys.exit(main())
