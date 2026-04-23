SHELL := /bin/bash

# ==========================================================
#                          source                          
# ==========================================================

SIMPLE_INIT     := $(CURDIR)/my_init.sh
TEST_BINARY_SRC := $(CURDIR)/binary_to_test_my_syscall.c
KERNEL_PATCH    := $(CURDIR)/linux.patch

# ==========================================================
#                        build paths                        
# ==========================================================

BUILD := $(CURDIR)/build

LINUX     := $(BUILD)/linux
LINUX_OUT := $(BUILD)/linux-out
BUSYBOX   := $(BUILD)/busybox
MUSL      := $(BUILD)/musl
APP       := $(BUILD)/app

MUSL_PREFIX := $(BUILD)/toolchain

INITRAMFS_DIR := $(BUILD)/initramfs
INITRAMFS_IMG := $(BUILD)/initramfs.cpio.gz

KERNEL_IMG     := $(LINUX_OUT)/arch/x86/boot/bzImage
KERNEL_HEADERS := $(LINUX_OUT)/headers

TEST_BINARY := $(APP)/mytest

# ==========================================================
#                       build options                       
# ==========================================================

SPAWN_KERNEL_BRANCH := my_spawn_implementation

KERNEL_TAG := v7.0
MUSL_TAG := v1.2.6
BUSYBOX_TAG := 1_36_1
JOBS := $(shell nproc)

CC := $(MUSL_PREFIX)/bin/musl-gcc
KERNEL_CC := gcc

all: run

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

$(BUILD)/musl/.built: $(KERNEL_HEADERS)/.done
	test -d $(MUSL) || git clone --depth 1 --branch $(MUSL_TAG) \
		https://git.musl-libc.org/git/musl $(MUSL)
	cd $(MUSL) && git checkout $(MUSL_TAG)
	cd $(MUSL) && ./configure \
		--prefix=$(MUSL_PREFIX) \
		--sysincludedir=$(KERNEL_HEADERS)/include
	cd $(MUSL) && make -j$(JOBS)
	cd $(MUSL) && make install
	mkdir -p $(dir $@)
	touch $@

# ==========================================================
#                  Busybox (static build)                  
# ==========================================================

$(BUSYBOX)/.cloned:
	test -d $(BUSYBOX) || git clone --depth 1 --branch $(BUSYBOX_TAG) \
		https://github.com/mirror/busybox.git $(BUSYBOX)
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
#                    Syscall test binary                    
# ==========================================================

$(TEST_BINARY): $(BUILD)/musl/.built $(TEST_BINARY_SRC)
	mkdir -p $(dir $(TEST_BINARY))
	$(CC) -static $(TEST_BINARY_SRC) -o $@

# ==========================================================
#                       Linux Kernel                       
# ==========================================================

$(LINUX)/.cloned:
	test -d $(LINUX) || git clone --depth 1 --branch $(KERNEL_TAG) \
		https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git \
		$(LINUX)
	cd $(LINUX) && git checkout $(KERNEL_TAG)
	mkdir -p $(dir $@)
	touch $@

$(LINUX_OUT)/.config: $(LINUX)/.cloned
	mkdir -p $(LINUX_OUT)
	cd $(LINUX) && make O=$(LINUX_OUT) defconfig

$(LINUX_OUT)/.patched: $(LINUX)/.cloned
	mkdir -p $(LINUX_OUT)
	cd $(LINUX) && \
		git fetch --all && \
		(git show-ref --verify --quiet refs/heads/$(SPAWN_KERNEL_BRANCH) || \
		 (git checkout $(KERNEL_TAG) && \
		  git checkout -b $(SPAWN_KERNEL_BRANCH) && \
		  git apply --3way $(CURDIR)/linux.patch))
	touch $@

$(KERNEL_IMG): $(SPAWN_SYSCALL_DST) $(LINUX_OUT)/.config $(LINUX_OUT)/.patched
	cd $(LINUX) && bear --append -- make O=$(LINUX_OUT) CC=$(KERNEL_CC) -j$(JOBS)

$(LINUX_OUT)/.prepared: $(LINUX_OUT)/.config $(LINUX_OUT)/.patched
	cd $(LINUX) && make O=$(LINUX_OUT) prepare scripts
	mkdir -p $(dir $@)
	touch $@

$(KERNEL_HEADERS)/.done: $(LINUX_OUT)/.prepared
	mkdir -p $(KERNEL_HEADERS)
	cd $(LINUX) && \
		make O=$(LINUX_OUT) headers_install \
			INSTALL_HDR_PATH=$(KERNEL_HEADERS)
	touch $@

# ==========================================================
#                         INITRAMFS                         
# ==========================================================

$(INITRAMFS_IMG): $(BUSYBOX)/.built $(TEST_BINARY) $(SIMPLE_INIT)
	mkdir -p $(INITRAMFS_DIR)/{bin,proc,sys,dev,sbin,usr/bin,usr/sbin}
	cd $(BUSYBOX) && make CONFIG_PREFIX=$(INITRAMFS_DIR) install
	cp $(TEST_BINARY) $(INITRAMFS_DIR)/
	cp $(SIMPLE_INIT) $(INITRAMFS_DIR)/init
	chmod +x $(INITRAMFS_DIR)/init
	cd $(INITRAMFS_DIR) && \
	find . | cpio -o -H newc | gzip > $(INITRAMFS_IMG)

# ==========================================================
#                        Run in QEMU                        
# ==========================================================

run: $(KERNEL_IMG) $(INITRAMFS_IMG)
	qemu-system-x86_64 \
		-kernel $(KERNEL_IMG) \
		-initrd $(INITRAMFS_IMG) \
		-append "console=ttyS0" \
		-nographic

# ==========================================================
#                           Clean                           
# ==========================================================

clean:
	rm -rf $(BUILD)
