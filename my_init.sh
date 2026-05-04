#!/bin/sh

set -e

panic() {
    echo "[init] ERROR: $1"
    echo "[init] Dropping to shell..."
    exec sh
}

log() {
    echo "[init] $1"
}

enable_spawn_debug() {
    log "enabling dynamic debug for sys_spawn"

    mkdir -p /sys/kernel/debug

    mount -t debugfs none /sys/kernel/debug 2>/dev/null || \
        log "debugfs mount failed or already mounted"

    echo 8 > /proc/sys/kernel/printk 2>/dev/null || \
        log "failed to raise kernel printk loglevel"

    if echo 'file kernel/sys_spawn.c +p' > /sys/kernel/debug/dynamic_debug/control 2>/dev/null; then
        log "dynamic debug enabled: kernel/sys_spawn.c"
        return 0
    fi

    if echo 'file sys_spawn.c +p' > /sys/kernel/debug/dynamic_debug/control 2>/dev/null; then
        log "dynamic debug enabled: sys_spawn.c"
        return 0
    fi

    if echo 'file kernel/sys_spawn.c +p' > /proc/dynamic_debug/control 2>/dev/null; then
        log "dynamic debug enabled via /proc: kernel/sys_spawn.c"
        return 0
    fi

    if echo 'file sys_spawn.c +p' > /proc/dynamic_debug/control 2>/dev/null; then
        log "dynamic debug enabled via /proc: sys_spawn.c"
        return 0
    fi

    log "failed to enable dynamic debug for sys_spawn"
}

# Mount filesystems
log "mounting /proc"
mount -t proc none /proc || panic "failed to mount /proc"

log "mounting /sys"
mount -t sysfs none /sys || panic "failed to mount /sys"

enable_spawn_debug

# Run your test
log "running syscall test"
if ! ./mytest; then
    panic "syscall test failed"
fi

log "test completed successfully"

# Try to power off
log "powering off"
if ! poweroff -f; then
    panic "poweroff failed"
fi

# Fallback (should not normally reach here)
log "poweroff returned unexpectedly"
exec sh
