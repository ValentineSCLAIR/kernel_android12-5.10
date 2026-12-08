#!/system/bin/sh
# ---------------------------------------------------------------------------
# satetsu_shigure_tune.sh - optional post-boot tuning for X6882 (MT6789)
#
# Run once per boot from a root shell:
#   su -c 'sh /data/local/tmp/satetsu_shigure_tune.sh'
#
# Scope: Android userspace settings only.  This script writes THP, zram,
# block-queue, schedutil, uclamp and TCP sysctls.  It deliberately does NOT
# touch /sys/class/power_supply/*, /sys/class/thermal/*, charging current,
# thermal trip points, or SELinux policy.  Every write is best-effort: a
# missing node or a rejected value is logged and skipped.
# ---------------------------------------------------------------------------

set -u

log() {
    echo "satetsu-tune: $*"
}

put() {
    [ -e "$1" ] || return 0
    if echo "$2" > "$1" 2>/dev/null; then
        log "$1 = $2"
    else
        log "skip $1 (write failed)"
    fi
}

wait_for_boot() {
    i=0
    while [ "$(getprop sys.boot_completed 2>/dev/null)" != "1" ]; do
        i=$((i + 1))
        if [ "$i" -ge 300 ]; then
            log "timed out waiting for sys.boot_completed=1"
            return 1
        fi
        sleep 1
    done
    log "sys.boot_completed=1"
    return 0
}

# /dev/ntsync is created by the in-tree driver with mode 0666; this also
# covers kernels that were patched before the mode was added.
fix_ntsync() {
    if [ -e /dev/ntsync ]; then
        chmod 0666 /dev/ntsync 2>/dev/null && \
            log "/dev/ntsync mode 0666" || \
            log "skip /dev/ntsync chmod (failed)"
    else
        log "skip /dev/ntsync (not present)"
    fi
}

fix_thp() {
    put /sys/kernel/mm/transparent_hugepage/enabled madvise
    put /sys/kernel/mm/transparent_hugepage/defrag defer+madvise
}

# zram only accepts a compressor change before the device is initialised.  If
# lz4 is not already selected, stop swap, remember disksize, reset the device,
# select lz4, restore disksize and bring swap back.  A mounted zram device is
# never reset because that would destroy live filesystem data.
fix_zram0() {
    dev=/dev/zram0
    sys=/sys/block/zram0
    alg_file="$sys/comp_algorithm"

    [ -e "$alg_file" ] || {
        log "skip $alg_file (not present)"
        return 0
    }

    alg="$(cat "$alg_file" 2>/dev/null || true)"
    case "$alg" in
        *"[lz4]"*)
            log "zram0 already uses lz4"
            return 0
            ;;
    esac

    if grep -qE '^(/dev/block)?/zram0[[:space:]]' /proc/mounts 2>/dev/null; then
        log "skip zram0 reset (device is mounted)"
        return 0
    fi

    was_swap=0
    if grep -qE '[[:space:]](/dev/block)?/zram0[[:space:]]' /proc/swaps 2>/dev/null; then
        was_swap=1
        if ! swapoff "$dev" 2>/dev/null; then
            log "skip zram0 reset (swapoff failed)"
            return 0
        fi
    fi

    disksize="$(cat "$sys/disksize" 2>/dev/null || echo 0)"
    case "$disksize" in
        ''|*[!0-9]*) disksize=0 ;;
    esac

    if ! echo 1 > "$sys/reset" 2>/dev/null; then
        log "skip zram0 reset (reset failed)"
        [ "$was_swap" = 1 ] && swapon "$dev" 2>/dev/null
        return 0
    fi

    if ! echo lz4 > "$alg_file" 2>/dev/null; then
        log "zram0 lz4 selection failed"
    fi

    if [ "$disksize" -gt 0 ] 2>/dev/null; then
        if echo "$disksize" > "$sys/disksize" 2>/dev/null; then
            log "zram0 disksize restored to $disksize bytes"
        else
            log "zram0 disksize restore failed"
        fi
    fi

    if [ "$was_swap" = 1 ]; then
        # The reset above erased the old swap signature.  Recreate it before
        # re-enabling the device so the original swap layout is usable again.
        if command -v mkswap >/dev/null 2>&1; then
            mkswap "$dev" >/dev/null 2>&1 || log "zram0 mkswap failed"
        fi
        if swapon "$dev" 2>/dev/null; then
            log "zram0 swap re-enabled"
        else
            log "zram0 swapon failed"
        fi
    fi

    log "zram0 compressor: $(cat "$alg_file" 2>/dev/null || echo unknown)"
}

fix_block_queues() {
    for q in /sys/block/*/queue; do
        [ -d "$q" ] || continue
        put "$q/read_ahead_kb" 128

        [ -r "$q/scheduler" ] || continue
        scheds="$(cat "$q/scheduler" 2>/dev/null || true)"
        case "$scheds" in
            *kyber*) put "$q/scheduler" kyber ;;
        esac
    done
}

fix_schedutil() {
    for cpu in /sys/devices/system/cpu/cpu[0-9]*; do
        [ -r "$cpu/cpufreq/scaling_governor" ] || continue
        gov="$(cat "$cpu/cpufreq/scaling_governor" 2>/dev/null || true)"
        [ "$gov" = "schedutil" ] || continue

        # 5.10 keeps governor attributes below cpufreq/schedutil/, while a
        # few vendor kernels flatten them directly below cpufreq/.
        put "$cpu/cpufreq/schedutil/up_rate_limit_us" 500
        put "$cpu/cpufreq/up_rate_limit_us" 500
    done
}

fix_top_app_uclamp() {
    # Android 12 uses cgroup v1 at /dev/cpuctl.  Keep a v2 fallback for
    # kernels that boot with the unified hierarchy.
    for base in /dev/cpuctl/top-app /sys/fs/cgroup/top-app; do
        [ -d "$base" ] || continue
        put "$base/cpu.uclamp.min" 512
        put "$base/cpu.uclamp.max" 1024
        put "$base/cpu.uclamp.latency_sensitive" 1
    done
}

fix_network() {
    put /proc/sys/net/core/default_qdisc fq
    put /proc/sys/net/ipv4/tcp_congestion_control bbr
}

wait_for_boot || true
fix_ntsync
fix_thp
fix_zram0
fix_block_queues
fix_schedutil
fix_top_app_uclamp
fix_network

log "done; no charging or thermal settings were changed"
