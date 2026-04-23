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

# Mount filesystems
log "mounting /proc"
mount -t proc none /proc || panic "failed to mount /proc"

log "mounting /sys"
mount -t sysfs none /sys || panic "failed to mount /sys"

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
