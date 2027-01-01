#!/bin/sh
# Non-blocking ADSP audio bring-up and CS35L45 wake setup for gts8wifi (SM-X700).
# Runs in gts8wifi-audio-setup.service AFTER qrtr-ns, pd-mapper, and tqftpserv
# so it never delays or blocks display manager startup.

set -eu

FW_ROOTS="${GTS8_FW_ROOTS:-/lib/firmware/updates /usr/lib/firmware/updates /lib/firmware /usr/lib/firmware}"
CS35L45_SYSFS="${GTS8_CS35L45_SYSFS:-/sys/bus/i2c/drivers/cs35l45}"
RPROC_ROOT="${GTS8_RPROC_ROOT:-/sys/class/remoteproc}"
SOUND_ROOT="${GTS8_SOUND_ROOT:-/sys/class/sound}"
AUDIO_WAIT_TICKS="${GTS8_AUDIO_WAIT_TICKS:-50}"

has_fw() {
    rel_pattern="$1"
    for root in ${FW_ROOTS}; do
        for candidate in "${root}"/${rel_pattern}; do
            if [ -f "${candidate}" ]; then
                return 0
            fi
        done
    done
    return 1
}

# Keep the four built-in CS35L45 speaker amplifiers out of runtime suspend:
# cs35l45 probes during kernel init before udev starts, and a runtime-suspend
# hibernate cycle leaves its hardware PLL unprogrammed on resume.
if [ -d "${CS35L45_SYSFS}" ]; then
    for amp_ctrl in "${CS35L45_SYSFS}"/*/power/control; do
        [ -w "${amp_ctrl}" ] || continue
        printf 'on' > "${amp_ctrl}" 2>/dev/null || true
    done
fi

# On no-ramdisk uniLoader boots, built-in qcom_q6v5_pas tries to auto-boot
# ADSP (remoteproc@30000000 -> qcom/sm8450/gts8wifi/adsp.mdt) before /dev/sda38
# is mounted, fails with -ENOENT, and never retries. Start it now that rootfs,
# droid-juicer firmware, and pd-mapper/qrtr-ns/tqftpserv are all running.
for dir in /lib/firmware/updates/qcom/sm8450/gts8wifi /lib/firmware/qcom/sm8450/gts8wifi; do
    if [ -f "${dir}/adsp.mbn" ] && [ ! -e "${dir}/adsp.mdt" ]; then
        ln -sf adsp.mbn "${dir}/adsp.mdt" 2>/dev/null || true
    fi
done

if [ -d "${RPROC_ROOT}" ] && (has_fw "qcom/sm8450/gts8wifi/adsp.mdt*" || has_fw "qcom/sm8450/gts8wifi/adsp.mbn*"); then
    started_adsp=0
    for rproc in "${RPROC_ROOT}"/remoteproc*; do
        [ -d "${rproc}" ] || continue
        [ -r "${rproc}/firmware" ] && [ -r "${rproc}/state" ] || continue
        rproc_fw="$(cat "${rproc}/firmware" 2>/dev/null || true)"
        case "${rproc_fw}" in
            *adsp.mdt|*adsp.mbn)
                rproc_state="$(cat "${rproc}/state" 2>/dev/null || true)"
                if [ "${rproc_state}" = "offline" ] && [ -w "${rproc}/state" ]; then
                    echo "gts8wifi-audio-setup: starting offline ADSP remoteproc (${rproc_fw}) for audio"
                    if printf 'start' > "${rproc}/state" 2>/dev/null; then
                        started_adsp=1
                    fi
                fi
                ;;
        esac
    done
    if [ "${started_adsp}" -eq 1 ]; then
        audio_wait=0
        while [ "${audio_wait}" -lt "${AUDIO_WAIT_TICKS}" ]; do
            has_card=0
            for card in "${SOUND_ROOT}"/card*; do
                if [ -e "${card}" ]; then
                    has_card=1
                    break
                fi
            done
            [ "${has_card}" -eq 1 ] && break
            sleep 0.1 2>/dev/null || sleep 1
            audio_wait=$((audio_wait + 1))
        done
    fi
fi
