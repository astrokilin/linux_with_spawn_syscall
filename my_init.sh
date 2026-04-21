#!/bin/sh

mount -t proc none /proc
mount -t sysfs none /sys

echo "[boot] running syscall test"
./mytest

exec sh
