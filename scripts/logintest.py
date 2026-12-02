#!/usr/bin/env python3
"""通过串口自动登录 YunxiaoOS live 系统，验证账号与内置工具。"""
import pexpect
import time

ISO = '/data/workspace/yunxiao-os/out/yunxiaoos-1.0-minimal-amd64.iso'
BASE = '/data/workspace/yunxiao-os/build/iso-amd64/live'

cmd = ' '.join([
    'qemu-system-x86_64 -m 2048 -smp 2 -display none -no-reboot -serial stdio',
    f'-kernel {BASE}/vmlinuz',
    f'-initrd {BASE}/initrd.img',
    '-append "boot=live components console=ttyS0 loglevel=3"',
    f'-cdrom {ISO}',
])

child = pexpect.spawn('/bin/bash', ['-c', cmd], timeout=300,
                      encoding='utf-8', codec_errors='replace')
child.logfile = open('/data/workspace/logintest.log', 'w')
child.logfile_read = child.logfile

try:
    child.expect('yunxiao login:', timeout=420)
    print('>>> 到达登录提示')

    child.sendline('yunxiao')
    idx = child.expect(['Password:', r'[\$#] $'], timeout=30)
    if idx == 0:
        print('>>> 提示输入密码，空密码直接回车')
        child.sendline('')
        child.expect(r'[\$#] $', timeout=60)
    print('>>> 登录成功')

    checks = [
        'id',
        'uname -r',
        'cat /etc/yunxiao-build',
        'sudo -n true && echo SUDO_NOPASSWD_OK',
        'hostnamectl --static 2>/dev/null || cat /etc/hostname',
        'ls /usr/local/bin',
    ]
    for c in checks:
        child.sendline(c)
        child.expect(r'[\$#] $', timeout=40)
        time.sleep(0.6)

    child.sendline('echo __TEST_DONE__')
    child.expect('__TEST_DONE__', timeout=30)
    print('>>> 所有指令执行完成')

    child.sendline('sudo poweroff')
    child.expect(pexpect.EOF, timeout=90)
    print('>>> 已关机，测试结束')
except Exception as exc:
    print('FAIL:', repr(exc)[:400])
finally:
    child.close(force=True)
