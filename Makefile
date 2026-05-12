SHELL := /bin/bash

# ==========================================================
#                          source
# ==========================================================

SIMPLE_INIT := $(CURDIR)/my_init.sh
TEST_BINARY_SRC := $(CURDIR)/binary_to_test_my_syscall.c
TEST_CHILD_SRC := $(CURDIR)/binary_to_be_launched.c
BENCH_CHILD_SRC := $(CURDIR)/bench_child.c
SPAWN_BENCH_SRC := $(CURDIR)/spawn_benchmark.c
KERNEL_PATCH := $(CURDIR)/linux.patch

# ==========================================================
#                       build options
# ==========================================================

SPAWN_KERNEL_BRANCH := my_spawn_implementation

KERNEL_SRC := https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git
KERNEL_TAG := v7.0

MUSL_SRC := https://git.musl-libc.org/git/musl
MUSL_TAG := v1.2.6

BUSYBOX_SRC := https://github.com/mirror/busybox.git
BUSYBOX_TAG := 1_36_1

JOBS := $(shell nproc)

KERNEL_CC := gcc

.PHONY: run run-debug clean kernel kernel-release kernel-debug

# ==========================================================
#                        build paths
# ==========================================================

BUILD := $(CURDIR)/build

LINUX := $(BUILD)/linux
LINUX_OUT_RELEASE := $(BUILD)/linux-out
LINUX_OUT_DEBUG   := $(BUILD)/linux-out-debug
LINUX_OUT := $(LINUX_OUT_RELEASE)

BUSYBOX := $(BUILD)/busybox

MUSL := $(BUILD)/musl
MUSL_PREFIX := $(BUILD)/toolchain
CC := $(MUSL_PREFIX)/bin/musl-gcc

APP := $(BUILD)/app

INITRAMFS_DIR := $(BUILD)/initramfs
INITRAMFS_IMG := $(BUILD)/initramfs.cpio.gz

KERNEL_IMG_RELEASE := $(LINUX_OUT_RELEASE)/arch/x86/boot/bzImage
KERNEL_IMG_DEBUG   := $(LINUX_OUT_DEBUG)/arch/x86/boot/bzImage

KERNEL_IMG := $(KERNEL_IMG_RELEASE)
# Headers are installed from release config.
# This is fine, because UAPI/syscall numbers come from the same patched source tree.
KERNEL_HEADERS := $(LINUX_OUT_RELEASE)/headers

TEST_BINARY := $(APP)/mytest
TEST_CHILD := $(APP)/hello_child

BENCH_CHILD := $(APP)/bench_child
SPAWN_BENCH := $(APP)/spawn_benchmark

# ==========================================================
#             rebuild kernel when patch changes
# ==========================================================

PATCH_STAMP := $(BUILD)/.patch.hash

$(PATCH_STAMP): $(KERNEL_PATCH)
	mkdir -p $(BUILD)
	sha256sum $(KERNEL_PATCH) > $@

# ==========================================================
#                 Musl (libc and toolchain)
# ==========================================================

$(MUSL)/.cloned:
	test -d $(MUSL) || git clone --depth 1 --branch $(MUSL_TAG) $(MUSL_SRC) $(MUSL)
	cd $(MUSL) && git checkout $(MUSL_TAG)
	mkdir -p $(dir $@)
	touch $@

$(MUSL)/.configured: $(MUSL)/.cloned $(KERNEL_HEADERS)/.done
	cd $(MUSL) && ./configure \
		--prefix=$(MUSL_PREFIX) \
		--sysincludedir=$(KERNEL_HEADERS)/include
	mkdir -p $(dir $@)
	touch $@
	
$(MUSL)/.built: $(MUSL)/.configured
	cd $(MUSL) && make -j$(JOBS)
	cd $(MUSL) && make install
	mkdir -p $(dir $@)
	touch $@

# ==========================================================
#                  Busybox (static build)
# ==========================================================

$(BUSYBOX)/.cloned:
	test -d $(BUSYBOX) || git clone --depth 1 --branch $(BUSYBOX_TAG) $(BUSYBOX_SRC) $(BUSYBOX)
	cd $(BUSYBOX) && git checkout $(BUSYBOX_TAG)
	cd $(BUSYBOX) && make distclean || true
	mkdir -p $(dir $@)
	touch $@

$(BUSYBOX)/.config: $(BUSYBOX)/.cloned
	cd $(BUSYBOX) && make mrproper || true
	cd $(BUSYBOX) && make allnoconfig
	cd $(BUSYBOX) && sed -i \
		-e 's/# CONFIG_STATIC is not set/CONFIG_STATIC=y/' \
		-e 's/CONFIG_STATIC=n/CONFIG_STATIC=y/' \
		-e 's/# CONFIG_SH is not set/CONFIG_SH=y/' \
		-e 's/CONFIG_SH=n/CONFIG_SH=y/' \
		-e 's/# CONFIG_ASH is not set/CONFIG_ASH=y/' \
		-e 's/CONFIG_ASH=n/CONFIG_ASH=y/' \
		-e 's/# CONFIG_CAT is not set/CONFIG_CAT=y/' \
		-e 's/CONFIG_CAT=n/CONFIG_CAT=y/' \
		-e 's/# CONFIG_ECHO is not set/CONFIG_ECHO=y/' \
		-e 's/CONFIG_ECHO=n/CONFIG_ECHO=y/' \
		-e 's/# CONFIG_LS is not set/CONFIG_LS=y/' \
		-e 's/CONFIG_LS=n/CONFIG_LS=y/' \
		-e 's/# CONFIG_MOUNT is not set/CONFIG_MOUNT=y/' \
		-e 's/CONFIG_MOUNT=n/CONFIG_MOUNT=y/' \
		-e 's/# CONFIG_UMOUNT is not set/CONFIG_UMOUNT=y/' \
		-e 's/CONFIG_UMOUNT=n/CONFIG_UMOUNT=y/' \
		-e 's/# CONFIG_MKDIR is not set/CONFIG_MKDIR=y/' \
		-e 's/CONFIG_MKDIR=n/CONFIG_MKDIR=y/' \
		-e 's/# CONFIG_MKNOD is not set/CONFIG_MKNOD=y/' \
		-e 's/CONFIG_MKNOD=n/CONFIG_MKNOD=y/' \
		-e 's/# CONFIG_DMESG is not set/CONFIG_DMESG=y/' \
		-e 's/CONFIG_DMESG=n/CONFIG_DMESG=y/' \
		-e 's/# CONFIG_PS is not set/CONFIG_PS=y/' \
		-e 's/CONFIG_PS=n/CONFIG_PS=y/' \
		-e 's/# CONFIG_PWD is not set/CONFIG_PWD=y/' \
		-e 's/CONFIG_PWD=n/CONFIG_PWD=y/' \
		-e 's/# CONFIG_CHMOD is not set/CONFIG_CHMOD=y/' \
		-e 's/CONFIG_CHMOD=n/CONFIG_CHMOD=y/' \
		-e 's/# CONFIG_POWEROFF is not set/CONFIG_POWEROFF=y/' \
		-e 's/CONFIG_POWEROFF=n/CONFIG_POWEROFF=y/' \
		.config
	# Ensure config is consistent
	cd $(BUSYBOX) && yes "" | make oldconfig

$(BUSYBOX)/.built: $(BUILD)/musl/.built $(KERNEL_HEADERS)/.done $(BUSYBOX)/.config
	cd $(BUSYBOX) && make -j$(JOBS) CC=$(CC) CFLAGS="-I$(KERNEL_HEADERS)/include"
	mkdir -p $(dir $@)
	touch $@

# ==========================================================
#                 Syscall testing binaries                 
# ==========================================================

$(TEST_BINARY): $(BUILD)/musl/.built $(TEST_BINARY_SRC)
	mkdir -p $(dir $@)
	$(CC) -static $(TEST_BINARY_SRC) -I$(KERNEL_HEADERS)/include -o $@

$(TEST_CHILD): $(BUILD)/musl/.built $(TEST_CHILD_SRC)
	mkdir -p $(dir $@)
	$(CC) -static $(TEST_CHILD_SRC) -I$(KERNEL_HEADERS)/include -o $@

$(BENCH_CHILD): $(BUILD)/musl/.built $(BENCH_CHILD_SRC)
	mkdir -p $(dir $@)
	$(CC) -static $(BENCH_CHILD_SRC) -I$(KERNEL_HEADERS)/include -o $@

$(SPAWN_BENCH): $(BUILD)/musl/.built $(SPAWN_BENCH_SRC)
	mkdir -p $(dir $@)
	$(CC) -static $(SPAWN_BENCH_SRC) -I$(KERNEL_HEADERS)/include -o $@

# ==========================================================
#                       Linux Kernel
# ==========================================================

kernel: kernel-release

kernel-release: $(KERNEL_IMG_RELEASE)

kernel-debug: $(KERNEL_IMG_DEBUG)

$(LINUX)/.cloned:
	test -d $(LINUX) || git clone --depth 1 --branch $(KERNEL_TAG) $(KERNEL_SRC) $(LINUX)
	cd $(LINUX) && git checkout $(KERNEL_TAG)
	mkdir -p $(dir $@)
	touch $@

$(LINUX)/.patched: $(LINUX)/.cloned $(PATCH_STAMP)
	cd $(LINUX) && \
		(git show-ref --verify --quiet refs/heads/$(SPAWN_KERNEL_BRANCH) || \
		(git checkout $(KERNEL_TAG) && \
		git checkout -b $(SPAWN_KERNEL_BRANCH) && \
		git apply --3way $(KERNEL_PATCH)))
	touch $@

$(LINUX_OUT_RELEASE)/.config: $(LINUX)/.cloned
	mkdir -p $(LINUX_OUT_RELEASE)
	cd $(LINUX) && make O=$(LINUX_OUT_RELEASE) defconfig
	cd $(LINUX_OUT_RELEASE) && $(LINUX)/scripts/config \
		--disable DEBUG_KERNEL \
		--disable DEBUG_INFO \
		--disable DYNAMIC_DEBUG
	cd $(LINUX) && make O=$(LINUX_OUT_RELEASE) olddefconfig

$(LINUX_OUT_DEBUG)/.config: $(LINUX)/.cloned
	mkdir -p $(LINUX_OUT_DEBUG)
	cd $(LINUX) && make O=$(LINUX_OUT_DEBUG) defconfig
	cd $(LINUX_OUT_DEBUG) && $(LINUX)/scripts/config \
		--enable PRINTK \
		--enable DEBUG_KERNEL \
		--enable DEBUG_FS \
		--enable DYNAMIC_DEBUG \
		--enable DEBUG_INFO \
		--enable KALLSYMS \
		--enable KALLSYMS_ALL \
		--enable FRAME_POINTER
	cd $(LINUX) && make O=$(LINUX_OUT_DEBUG) olddefconfig

$(KERNEL_IMG_RELEASE): $(LINUX_OUT_RELEASE)/.config $(LINUX)/.patched
	cd $(LINUX) && bear --append -- make O=$(LINUX_OUT_RELEASE) CC=$(KERNEL_CC) -j$(JOBS)

$(KERNEL_IMG_DEBUG): $(LINUX_OUT_DEBUG)/.config $(LINUX)/.patched
	cd $(LINUX) && bear --append -- make O=$(LINUX_OUT_DEBUG) CC=$(KERNEL_CC) -j$(JOBS)

$(LINUX_OUT_RELEASE)/.prepared: $(LINUX_OUT_RELEASE)/.config $(LINUX)/.patched
	cd $(LINUX) && make O=$(LINUX_OUT_RELEASE) prepare scripts
	mkdir -p $(dir $@)
	touch $@

$(KERNEL_HEADERS)/.done: $(LINUX_OUT_RELEASE)/.prepared
	mkdir -p $(KERNEL_HEADERS)
	cd $(LINUX) && \
		make O=$(LINUX_OUT_RELEASE) headers_install \
		INSTALL_HDR_PATH=$(KERNEL_HEADERS)
	touch $@

# ==========================================================
#                         INITRAMFS
# ==========================================================

$(INITRAMFS_IMG): $(BUSYBOX)/.built $(TEST_BINARY) $(TEST_CHILD) $(BENCH_CHILD) $(SPAWN_BENCH) $(SIMPLE_INIT)
	mkdir -p $(INITRAMFS_DIR)/{bin,proc,sys,dev,sbin,usr/bin,usr/sbin}
	cd $(BUSYBOX) && make CONFIG_PREFIX=$(INITRAMFS_DIR) install
	cp $(TEST_BINARY) $(INITRAMFS_DIR)/
	cp $(TEST_CHILD) $(INITRAMFS_DIR)/
	cp $(BENCH_CHILD) $(INITRAMFS_DIR)/
	cp $(SPAWN_BENCH) $(INITRAMFS_DIR)/
	cp $(SIMPLE_INIT) $(INITRAMFS_DIR)/init
	chmod +x $(INITRAMFS_DIR)/init
	chmod +x $(INITRAMFS_DIR)/mytest
	chmod +x $(INITRAMFS_DIR)/hello_child
	chmod +x $(INITRAMFS_DIR)/bench_child
	chmod +x $(INITRAMFS_DIR)/spawn_benchmark
	cd $(INITRAMFS_DIR) && \
	find . | cpio -o -H newc | gzip > $(INITRAMFS_IMG)

# ==========================================================
#                        Run in QEMU
# ==========================================================

run: $(KERNEL_IMG_RELEASE) $(INITRAMFS_IMG)
	qemu-system-x86_64 \
		-kernel $(KERNEL_IMG_RELEASE) \
		-initrd $(INITRAMFS_IMG) \
		-append "console=ttyS0" \
		-nographic

run-debug: $(KERNEL_IMG_DEBUG) $(INITRAMFS_IMG)
	qemu-system-x86_64 \
		-kernel $(KERNEL_IMG_DEBUG) \
		-initrd $(INITRAMFS_IMG) \
		-append "console=ttyS0" \
		-nographic

# ==========================================================
#                           Clean
# ==========================================================

clean:
	rm -rf $(BUILD)
