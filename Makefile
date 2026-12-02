# ============================================================
#  YunxiaoOS — 构建快捷入口
#
#    make                # amd64 + arm64，minimal
#    make amd64          # 只编 x86_64
#    make arm64          # 只编 aarch64
#    make desktop        # 桌面版（双架构）
#    make docker         # 用容器构建（宿主机不需要装依赖）
#    make clean
# ============================================================

SHELL   := /bin/bash
ARCH    ?= all
PROFILE ?= minimal
SUDO    := $(shell [ "$$(id -u)" = "0" ] && echo "" || echo "sudo")

.PHONY: all amd64 arm64 desktop minimal docker clean check help

all:
	$(SUDO) ./build.sh --arch=$(ARCH) --profile=$(PROFILE)

amd64:
	$(SUDO) ./build.sh --arch=amd64 --profile=$(PROFILE)

arm64:
	$(SUDO) ./build.sh --arch=arm64 --profile=$(PROFILE)

desktop:
	$(SUDO) ./build.sh --arch=all --profile=desktop

minimal:
	$(SUDO) ./build.sh --arch=all --profile=minimal

docker:
	docker build -t yunxiao-builder .
	docker run --rm --privileged -v "$$PWD/out:/src/out" yunxiao-builder ./build.sh --arch=$(ARCH) --profile=$(PROFILE)

check:
	@echo "--- 语法检查 ---"
	@bash -n build.sh && echo "build.sh OK"
	@for f in scripts/*.sh overlay/usr/local/bin/*; do \
	    bash -n "$$f" && echo "$$f OK"; \
	done

clean:
	$(SUDO) ./build.sh clean

help:
	@sed -n '2,14p' Makefile
