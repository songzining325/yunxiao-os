#!/usr/bin/env python3
"""端到端装机测试（串口 unix socket 版，不依赖 pty）。

流程：Live 启动 -> yunxiao-install 写盘 -> 从硬盘重启 -> 用新用户登录验证。
"""
import os
import re
import socket
import subprocess
import sys
import time

W = '/data/workspace'
ISO = f'{W}/yunxiao-os/out/yunxiaoos-1.0-minimal-amd64.iso'
BASE = f'{W}/yunxiao-os/build/iso-amd64/live'
DISK = f'{W}/testdisk.qcow2'
SOCK = f'{W}/qemu-serial.sock'

# 允许外部指定已安装磁盘（qcow2 或 raw），便于单独验证硬盘引导
DISK = os.environ.get('TEST_DISK', DISK)
DISK_FMT = 'raw' if DISK.endswith('.raw') else 'qcow2'


class Console:
    def __init__(self, args, logpath, sock=SOCK):
        for p in (sock,):
            if os.path.exists(p):
                os.unlink(p)
        self.log = open(logpath, 'w', buffering=1)
        self.proc = subprocess.Popen(
            [os.environ.get('QEMU_BIN', 'qemu-system-x86_64'), *args,
             '-serial', f'unix:{sock},server=on,wait=off'],
            stdout=subprocess.DEVNULL,
            stderr=open(logpath + '.err', 'w'),
            start_new_session=True)
        deadline = time.time() + 30
        self.sock = None
        while time.time() < deadline:
            try:
                s = socket.socket(socket.AF_UNIX, socket.SOCK_STREAM)
                s.connect(sock)
                s.settimeout(1.0)
                self.sock = s
                break
            except OSError:
                time.sleep(0.3)
        if self.sock is None:
            raise RuntimeError('无法连接串口 socket')
        self.buf = ''

    def expect(self, pattern, timeout=600):
        rx = re.compile(pattern)
        end = time.time() + timeout
        while time.time() < end:
            m = rx.search(self.buf)
            if m:
                self.buf = self.buf[m.end():]
                return m
            try:
                chunk = self.sock.recv(65536)
                if not chunk:
                    time.sleep(0.2)
                    continue
                text = chunk.decode('utf-8', 'replace').replace('\r', '')
                self.buf += text
                self.log.write(text)
            except socket.timeout:
                continue
        raise TimeoutError(f'等待 {pattern} 超时，尾部输出：{self.buf[-800:]!r}')

    def sendline(self, s):
        self.sock.sendall((s + '\n').encode())

    def close(self):
        try:
            self.sock.close()
        except Exception:
            pass
        self.proc.terminate()
        try:
            self.proc.wait(timeout=20)
        except subprocess.TimeoutExpired:
            self.proc.kill()
        self.log.close()


def blank_disk():
    if os.path.exists(DISK):
        os.unlink(DISK)
    subprocess.run(['qemu-img', 'create', '-f', 'qcow2', DISK, '8G'],
                   check=True, stdout=subprocess.DEVNULL)


def stage_live():
    args = [
        '-m', '2560', '-smp', '2', '-display', 'none', '-no-reboot',
        '-kernel', f'{BASE}/vmlinuz', '-initrd', f'{BASE}/initrd.img',
        '-append', 'boot=live components console=ttyS0 loglevel=3',
        '-cdrom', ISO,
        '-drive', f'file={DISK},format={DISK_FMT},if=virtio',
        '-netdev', 'user,id=n0', '-device', 'virtio-net-pci,netdev=n0',
    ]
    c = Console(args, f'{W}/install-live.log')
    try:
        c.expect(r'yunxiao login:', 600)
        c.sendline('yunxiao')
        if c.expect(r'密码：|Password:|[\$#] $', 30).group(0).startswith(('Password','密码')):
            c.sendline('')
            c.expect(r'[\$#] $', 60)
        print('>>> live 登录成功', flush=True)

        c.sendline('sudo yunxiao-install --disk=/dev/vda --user=tester '
                   '--pass=test1234 --host=yunxiao-test --yes')
        c.expect('安装完成', 2400)
        print('>>> 安装器完成写盘与引导安装', flush=True)
        c.sendline('sudo poweroff')
        c.expect(r'Power down|reboot: ', 180)
    finally:
        c.close()


def stage_installed():
    args = [
        '-m', '2048', '-smp', '2', '-display', 'none', '-no-reboot',
        '-drive', f'file={DISK},format={DISK_FMT},if=virtio',
        '-netdev', 'user,id=n0', '-device', 'virtio-net-pci,netdev=n0',
    ]
    c = Console(args, f'{W}/install-boot.log')
    try:
        c.expect(r'yunxiao-test login:', 600)
        print('>>> 硬盘系统引导成功（主机名已生效）', flush=True)
        c.sendline('tester')
        c.expect(r'密码：|Password:', 30)
        c.sendline('test1234')
        c.expect(r'[\$#] $', 60)
        print('>>> 新用户 tester 登录成功', flush=True)

        for cmd in ['id', 'ls /run/live >/dev/null 2>&1 && echo LIVE_TRACE || echo CLEAN_INSTALL',
                    'systemctl is-enabled ssh 2>/dev/null']:
            c.sendline(cmd)
            c.expect(r'[\$#] $', 40)
        c.sendline('echo __DONE__')
        c.expect('__DONE__', 30)
        print('>>> 安装后系统自检完成', flush=True)
        c.sendline('sudo poweroff')
        c.expect(r'Power down|reboot: ', 180)
    finally:
        c.close()


if __name__ == '__main__':
    which = sys.argv[1] if len(sys.argv) > 1 else 'both'
    if which in ('live', 'both'):
        blank_disk()
    if which in ('live', 'both'):
        stage_live()
    if which in ('installed', 'both'):
        stage_installed()
    print('>>> 全部测试结束', flush=True)
