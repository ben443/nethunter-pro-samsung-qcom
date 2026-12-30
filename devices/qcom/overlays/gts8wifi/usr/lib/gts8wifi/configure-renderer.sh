#!/bin/sh
# Dynamic GPU renderer & CPU scaling setup for Samsung Galaxy Tab S8 Wi-Fi (gts8wifi).
#
# Runs after droid-juicer.service and before display managers start:
# - When Adreno 730 firmware (a730_zap, a730_sqe, gmu_gen70000) and the DRM
#   render node (/dev/dri/renderD128) are present, leaves renderer overrides
#   empty so Mesa Freedreno/Turnip hardware acceleration runs at full speed.
# - Otherwise writes safe CPU software-rendering fallbacks to /run/gts8wifi-renderer/
#   and /run/environment.d/60-gts8wifi-renderer.conf so the UI still boots cleanly.
# - Sets an interactive cpufreq governor (schedutil/ondemand) if stuck on powersave.

set -eu

RUN_DIR="${GTS8_RUN_DIR:-/run}"
RENDER_DIR="${RUN_DIR}/gts8wifi-renderer"
ENVD_DIR="${RUN_DIR}/environment.d"
RENDER_NODE="${GTS8_RENDER_NODE:-/dev/dri/renderD128}"
CPUFREQ_ROOT="${GTS8_CPUFREQ_ROOT:-/sys/devices/system/cpu/cpufreq}"
FW_ROOTS="${GTS8_FW_ROOTS:-/lib/firmware/updates /usr/lib/firmware/updates /lib/firmware /usr/lib/firmware}"
FW_UPDATES_DIR="${GTS8_FW_UPDATES_DIR:-/lib/firmware/updates/qcom/sm8450/gts8wifi}"
FW_BASE_DIR="${GTS8_FW_BASE_DIR:-/lib/firmware/qcom/sm8450/gts8wifi}"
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

# Mirror droid-juicer firmware extracted into /lib/firmware/updates/qcom/sm8450/gts8wifi
# into /lib/firmware/qcom/sm8450/gts8wifi so userspace daemons (pd-mapper) and
# remoteproc lookups find adsp.mdt, .bNN segments, and .jsn maps in both locations.
if [ -d "${FW_UPDATES_DIR}" ]; then
    mkdir -p "${FW_BASE_DIR}" 2>/dev/null || true
    for src in "${FW_UPDATES_DIR}"/*; do
        [ -e "${src}" ] || continue
        base="$(basename "${src}")"
        if [ ! -e "${FW_BASE_DIR}/${base}" ]; then
            ln -s "${src}" "${FW_BASE_DIR}/${base}" 2>/dev/null || true
        fi
    done
fi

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
# is mounted, fails with -ENOENT, and never retries. Start it now that rootfs
# and droid-juicer firmware are available so q6apm/q6prm and the ALSA sound
# card (Samsung-Galaxy-Tab-S8) probe before user audio sessions start.
if [ -d "${RPROC_ROOT}" ] && has_fw "qcom/sm8450/gts8wifi/adsp.mdt*"; then
    started_adsp=0
    for rproc in "${RPROC_ROOT}"/remoteproc*; do
        [ -d "${rproc}" ] || continue
        [ -r "${rproc}/firmware" ] && [ -r "${rproc}/state" ] || continue
        rproc_fw="$(cat "${rproc}/firmware" 2>/dev/null || true)"
        case "${rproc_fw}" in
            *adsp.mdt|*adsp.mbn)
                rproc_state="$(cat "${rproc}/state" 2>/dev/null || true)"
                if [ "${rproc_state}" = "offline" ] && [ -w "${rproc}/state" ]; then
                    echo "gts8wifi-gpu-setup: starting offline ADSP remoteproc (${rproc_fw}) for audio"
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

# Wait briefly (up to 2s) for drm/msm to finish registering /dev/dri/renderD128
wait_count=0
while [ ! -e "${RENDER_NODE}" ] && [ "${wait_count}" -lt 20 ]; do
    sleep 0.1 2>/dev/null || sleep 1
    wait_count=$((wait_count + 1))
done

HW_GPU=0
if [ -e "${RENDER_NODE}" ] \
    && (has_fw "qcom/sm8450/gts8wifi/a730_zap.mdt*" || has_fw "qcom/sm8450/gts8wifi/a730_zap.mbn*") \
    && has_fw "qcom/a730_sqe.fw*" \
    && has_fw "qcom/gmu_gen70000.bin*"; then
    HW_GPU=1
fi

mkdir -p "${RENDER_DIR}" "${ENVD_DIR}"

if [ "${HW_GPU}" -eq 1 ]; then
    echo "gts8wifi-gpu-setup: Adreno 730 firmware and ${RENDER_NODE} detected; enabling hardware GPU acceleration"
    # Keep full Adreno 730 Freedreno hardware acceleration, use GTK4's GL
    # backend instead of Turnip Vulkan, and disable UBWC tiling compression to
    # prevent tiled snow/glyph corruption across GTK4, wlroots, and DPU.
    cat > "${ENVD_DIR}/60-gts8wifi-renderer.conf" <<'EOF'
GSK_RENDERER=gl
FD_MESA_DEBUG=noubwc
TU_DEBUG=noubwc
EOF
    for dm in phosh greetd; do
        cat > "${RENDER_DIR}/${dm}.env" <<'EOF'
WLR_NO_HARDWARE_CURSORS=1
GSK_RENDERER=gl
FD_MESA_DEBUG=noubwc
TU_DEBUG=noubwc
EOF
    done
    for dm in lightdm gdm sddm; do
        cat > "${RENDER_DIR}/${dm}.env" <<'EOF'
GSK_RENDERER=gl
FD_MESA_DEBUG=noubwc
TU_DEBUG=noubwc
EOF
    done
else
    echo "gts8wifi-gpu-setup: Adreno 730 firmware or ${RENDER_NODE} missing; enabling software rendering fallback"
    cat > "${ENVD_DIR}/60-gts8wifi-renderer.conf" <<'EOF'
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
EOF
    cat > "${RENDER_DIR}/phosh.env" <<'EOF'
WLR_RENDERER=pixman
WLR_NO_HARDWARE_CURSORS=1
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
EOF
    cat > "${RENDER_DIR}/greetd.env" <<'EOF'
WLR_RENDERER=pixman
WLR_NO_HARDWARE_CURSORS=1
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
KWIN_COMPOSE=Q
QT_QUICK_BACKEND=software
EOF
    cat > "${RENDER_DIR}/lightdm.env" <<'EOF'
LIBGL_ALWAYS_SOFTWARE=1
MIR_MESA_KMS_DISABLE_MODESET_PROBE=1
EOF
    cat > "${RENDER_DIR}/gdm.env" <<'EOF'
LIBGL_ALWAYS_SOFTWARE=1
GSK_RENDERER=cairo
MUTTER_DEBUG_FORCE_KMS_MODE=simple
EOF
    cat > "${RENDER_DIR}/sddm.env" <<'EOF'
LIBGL_ALWAYS_SOFTWARE=1
KWIN_COMPOSE=Q
QT_QUICK_BACKEND=software
EOF
fi

# Ensure SM8450 CPUs use a responsive frequency governor (never stuck on powersave)
if [ -d "${CPUFREQ_ROOT}" ]; then
    for policy in "${CPUFREQ_ROOT}"/policy*; do
        [ -d "${policy}" ] || continue
        avail_file="${policy}/scaling_available_governors"
        gov_file="${policy}/scaling_governor"
        [ -r "${avail_file}" ] && [ -w "${gov_file}" ] || continue
        avail="$(cat "${avail_file}" 2>/dev/null || true)"
        case " ${avail} " in
            *" schedutil "*)
                printf 'schedutil' > "${gov_file}" 2>/dev/null || true
                ;;
            *" ondemand "*)
                printf 'ondemand' > "${gov_file}" 2>/dev/null || true
                ;;
        esac
    done
fi
