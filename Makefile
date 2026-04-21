SHELL := /bin/bash

# ==========================================================
#                           Paths                           
# ==========================================================

BUILD := $(CURDIR)/build

LINUX := $(BUILD)/linux
LINUX_OUT := $(BUILD)/linux-out
BUSYBOX := $(BUILD)/busybox
MUSL := $(BUILD)/musl
APP := $(BUILD)/app

MUSL_PREFIX := $(BUILD)/toolchain

INITRAMFS_DIR := $(BUILD)/initramfs
INITRAMFS_IMG := $(BUILD)/initramfs.cpio.gz

KERNEL_IMG := $(BUILD)/kernel/bzImage

# ==========================================================
#                       build options                       
# ==========================================================

SPAWN_KERNEL_BRANCH := my_spawn_implementation

KERNEL_TAG := v6.9
JOBS := $(shell nproc)

CC := $(MUSL_PREFIX)/bin/musl-gcc

all: run

# ==========================================================
#             rebuild kernel when patch changes             
# ==========================================================

KERNEL_PATCH := linux.patch
PATCH_STAMP := $(BUILD)/.patch.hash

$(PATCH_STAMP): $(KERNEL_PATCH)
	mkdir -p $(BUILD)
	sha256sum $(KERNEL_PATCH) > $@

# ==========================================================
#                 Musl (libc and toolchain)                 
# ==========================================================

$(BUILD)/musl/.built:
	test -d $(MUSL) || git clone https://git.musl-libc.org/git/musl $(MUSL)
	cd $(MUSL) && git checkout v1.2.5
	cd $(MUSL) && ./configure --prefix=$(MUSL_PREFIX)
	cd $(MUSL) && make -j$(JOBS)
	cd $(MUSL) && make install
	mkdir -p $(dir $@)
	touch $@

# ==========================================================
#                  Busybox (static build)                  
# ==========================================================

$(BUILD)/busybox/.built: $(BUILD)/musl/.built
	test -d $(BUSYBOX) || git clone https://busybox.net/git/busybox.git $(BUSYBOX)
	cd $(BUSYBOX) && make distclean || true
	cd $(BUSYBOX) && make defconfig
	cd $(BUSYBOX) && sed -i 's/\# CONFIG_STATIC is not set/CONFIG_STATIC=y/' .config
	cd $(BUSYBOX) && make -j$(JOBS) CC=$(CC)
	mkdir -p $(BUILD)/rootfs/bin
	cp $(BUSYBOX)/busybox $(BUILD)/rootfs/bin/
	mkdir -p $(dir $@)
	touch $@

# ==========================================================
#                    Syscall test binary                    
# ==========================================================

$(APP)/mytest: $(BUILD)/musl/.built binary_to_test_my_syscall.c
	$(CC) -static $(CURDIR)/binary_to_test_my_syscall.c -o $@

# ==========================================================
#                       Linux Kernel                       
# ==========================================================

$(LINUX)/.cloned:
	test -d $(LINUX) || git clone \
		https://git.kernel.org/pub/scm/linux/kernel/git/stable/linux.git \
		$(LINUX)
	cd $(LINUX) && git checkout $(KERNEL_TAG)
	mkdir -p $(dir $@)
	touch $@

$(LINUX_OUT)/.config: $(LINUX)/.cloned
	mkdir -p $(LINUX_OUT)
	cd $(LINUX) && \
		make O=$(LINUX_OUT) defconfig

$(LINUX)/.patched: $(LINUX)/.cloned
	cd $(LINUX) && \
		git fetch --all && \
		(git show-ref --verify --quiet refs/heads/$(SPAWN_KERNEL_BRANCH) || \
		 (git checkout $(KERNEL_TAG) && \
		  git checkout -b $(SPAWN_KERNEL_BRANCH) && \
		  git apply --force $(CURDIR)/linux.patch))
	touch $@

$(KERNEL_IMG): $(SPAWN_SYSCALL_DST) $(LINUX_OUT)/.config $(LINUX_OUT)/.patched
	cd $(LINUX) && \
		make O=$(LINUX_OUT) -j$(JOBS)
	mkdir -p $(BUILD)/kernel
	cp $(KERNEL_OUT)/arch/x86/boot/bzImage $(KERNEL_IMG)

# ==========================================================
#                         INITRAMFS                         
# ==========================================================

$(INITRAMFS_IMG): $(BUILD)/busybox/.built $(BUILD)/app/.built
	mkdir -p $(INITRAMFS_DIR)
	mkdir -p $(INITRAMFS_DIR)/{bin,proc,sys,dev}
	cp $(BUILD)/rootfs/bin/busybox $(INITRAMFS_DIR)/bin/
	cp $(APP)/mytest $(INITRAMFS_DIR)/
	cp $(CURDIR)/my_init.sh $(INITRAMFS_DIR)/init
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
