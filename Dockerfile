# ============================================================
#  YunxiaoOS 构建容器
#
#  构建 amd64（在 x86 主机上原生跑）:
#    docker build -t yunxiao-builder .
#    docker run --rm --privileged \
#      -v "$PWD/out:/src/out" yunxiao-builder ./build.sh --arch=amd64
#
#  构建 arm64（x86 主机上通过 qemu 模拟整个容器）:
#    docker buildx build --platform linux/arm64 -t yunxiao-builder-arm64 .
#    docker run --rm --privileged \
#      -v "$PWD/out:/src/out" yunxiao-builder-arm64 ./build.sh --arch=arm64
#
#  一次出两个（x86 主机，mksquashfs 在 arm64 下走模拟，慢但可用）:
#    docker run --rm --privileged -v "$PWD/out:/src/out" yunxiao-builder ./build.sh --arch=all
# ============================================================
FROM debian:trixie-slim

ENV DEBIAN_FRONTEND=noninteractive
ENV LC_ALL=C.UTF-8

RUN apt-get update && apt-get install -y --no-install-recommends \
        debootstrap \
        squashfs-tools \
        xorriso \
        mtools \
        dosfstools \
        grub-common \
        grub-pc-bin \
        grub-efi-amd64-bin \
        grub-efi-arm64-bin \
        rsync \
        qemu-user-static \
        binfmt-support \
        uuid-runtime \
        kmod \
        file \
        ca-certificates \
        fdisk \
        parted \
        gdisk \
    && rm -rf /var/lib/apt/lists/*

WORKDIR /src
COPY . /src

# Windows 上导出的源码没有执行位，统一修正
RUN chmod +x /src/build.sh /src/scripts/*.sh \
 && chmod +x /src/overlay/usr/local/bin/* 2>/dev/null || true

VOLUME ["/src/out"]

ENTRYPOINT ["/src/build.sh"]
CMD ["--arch=all"]
