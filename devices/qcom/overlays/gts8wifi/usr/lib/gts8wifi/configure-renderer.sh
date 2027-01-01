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

# droid-juicer squashes .mdt + .bNN into a single .mbn ELF, while
# sm8450-samsung-gts8wifi.dtb requests .mdt names (a730_zap.mdt, adsp.mdt).
# Linux's qcom_mdt_bins_are_split() transparently loads squashed .mbn images
# under .mdt filenames, so ensure .mdt -> .mbn symlinks exist in both
# /lib/firmware/updates and /lib/firmware.
ensure_mdt_links() {
    dir="$1"
    [ -d "${dir}" ] || return 0
    for mbn in "${dir}"/*.mbn; do
        [ -f "${mbn}" ] || continue
        mdt="${mbn%.mbn}.mdt"
        if [ ! -e "${mdt}" ]; then
            ln -sf "$(basename "${mbn}")" "${mdt}" 2>/dev/null || true
        fi
    done
}

# Mirror droid-juicer firmware extracted into /lib/firmware/updates/qcom/sm8450/gts8wifi
# into /lib/firmware/qcom/sm8450/gts8wifi so userspace daemons (pd-mapper) and
# kernel request_firmware() lookups find a730_zap, adsp, and .jsn maps in both locations.
if [ -d "${FW_UPDATES_DIR}" ]; then
    ensure_mdt_links "${FW_UPDATES_DIR}"
    mkdir -p "${FW_BASE_DIR}" 2>/dev/null || true
    for src in "${FW_UPDATES_DIR}"/*; do
        [ -e "${src}" ] || continue
        base="$(basename "${src}")"
        if [ ! -e "${FW_BASE_DIR}/${base}" ]; then
            ln -sf "${src}" "${FW_BASE_DIR}/${base}" 2>/dev/null || true
        fi
    done
fi
ensure_mdt_links "${FW_BASE_DIR}"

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
    rm -f "${ENVD_DIR}/60-gts8wifi-renderer.conf"
    # Keep hardware GL/Freedreno enabled (avoid FD_MESA_DEBUG=noubwc in the
    # Wayland compositor, which breaks Adreno 730 GBM/DPU scanout); only
    # disable DRM hardware cursor planes on wlroots (phosh/phrog) to avoid
    # bonded-DSI DPU cursor stalls.
    for dm in phosh greetd; do
        printf 'WLR_NO_HARDWARE_CURSORS=1\n' > "${RENDER_DIR}/${dm}.env"
    done
    for dm in lightdm gdm sddm; do
        : > "${RENDER_DIR}/${dm}.env"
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
