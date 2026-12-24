#!/bin/sh

# Build Debian kernel packages (linux-image + linux-headers) for Samsung Galaxy S20 FE 5G (r8q)
# Designed to work out-of-the-box with:
#   https://github.com/ben443/Linux-mainline-nethunter-pro.git (branch: kali/master)
# as well as any mainline SM8250 Linux tree.
#
# Usage:
#   KERNEL_SRC=/path/to/Linux-mainline-nethunter-pro sh devices/qcom/build-kernel-r8q.sh
#
# Optional environment variables:
#   BASE_CONFIG     Base .config file to start from (default: arm64 defconfig + in-tree sm8250.config/r8q.config)
#   FRAGMENT        Kconfig fragment to merge on top (default: devices/qcom/kernel/r8q.fragment)
#   CROSS_COMPILE   Cross-compiler prefix (auto-set to aarch64-linux-gnu- on non-arm64 hosts)
#   KDEB_PKGVERSION Debian package version suffix (default: 1.0-r8q)
#   JOBS            Parallel build jobs (default: nproc)
#   OUTPUT_DIR      Where to copy linux-image/linux-headers .debs (default: packages/r8q)
#   INSTALL_TO_REPO Set to 1 (default) to copy outputs into OUTPUT_DIR and update the r8q overlay DTB
#   APPLY_DT_PATCHES Set to 1 (default) to apply devices/qcom/kernel/patches/*.patch when missing

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
REPO_ROOT="$(CDPATH='' cd -- "${SCRIPT_DIR}/../.." && pwd)"

if [ -z "${KERNEL_SRC:-}" ]; then
    echo "ERROR: set KERNEL_SRC to a Linux kernel source tree (e.g. ben443/Linux-mainline-nethunter-pro)" >&2
    exit 1
fi
if [ ! -f "${KERNEL_SRC}/Makefile" ] || [ ! -f "${KERNEL_SRC}/scripts/kconfig/merge_config.sh" ]; then
    echo "ERROR: KERNEL_SRC does not look like a Linux kernel source tree: ${KERNEL_SRC}" >&2
    exit 1
fi
KERNEL_SRC="$(CDPATH='' cd -- "${KERNEL_SRC}" && pwd)"

FRAGMENT="${FRAGMENT:-${SCRIPT_DIR}/kernel/r8q.fragment}"
if [ ! -s "${FRAGMENT}" ]; then
    echo "ERROR: r8q Kconfig fragment not found: ${FRAGMENT}" >&2
    exit 1
fi
case "${FRAGMENT}" in
    
    /*) ;;
    *) FRAGMENT="${PWD}/${FRAGMENT}" ;;
esac

OUTPUT_DIR="${OUTPUT_DIR:-${REPO_ROOT}/packages/r8q}"
case "${OUTPUT_DIR}" in
    /*) ;;
    *) OUTPUT_DIR="${PWD}/${OUTPUT_DIR}" ;;
esac

INSTALL_TO_REPO="${INSTALL_TO_REPO:-1}"
APPLY_DT_PATCHES="${APPLY_DT_PATCHES:-1}"
KDEB_PKGVERSION="${KDEB_PKGVERSION:-1.0-r8q}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

HOST_ARCH="$(uname -m)"
if [ -z "${CROSS_COMPILE:-}" ] && [ "${HOST_ARCH}" != "aarch64" ] && [ "${HOST_ARCH}" != "arm64" ]; then
    CROSS_COMPILE="aarch64-linux-gnu-"
fi

MAKE_ARGS="ARCH=arm64"
if [ -n "${CROSS_COMPILE:-}" ]; then
    MAKE_ARGS="${MAKE_ARGS} CROSS_COMPILE=${CROSS_COMPILE}"
fi

PATCH_DIR="${SCRIPT_DIR}/kernel/patches"
if [ "${APPLY_DT_PATCHES}" = "1" ] && [ -d "${PATCH_DIR}" ]; then
    DTSI="${KERNEL_SRC}/arch/arm64/boot/dts/qcom/sm8250-samsung-common.dtsi"
    for dt_patch in "${PATCH_DIR}"/*.patch; do
        [ -f "${dt_patch}" ] || continue
        if [ -f "${DTSI}" ] && grep -q "protected-clocks" "${DTSI}" && grep -q "panel-info" "${DTSI}"; then
            echo "==> r8q DT display fix already present in ${DTSI}; skipping $(basename "${dt_patch}")"
            continue
        fi
        if command -v patch >/dev/null 2>&1; then
            if patch -d "${KERNEL_SRC}" -p1 --dry-run --batch --forward < "${dt_patch}" >/dev/null 2>&1; then
                echo "==> Applying DT patch: $(basename "${dt_patch}")"
                patch -d "${KERNEL_SRC}" -p1 --batch --forward < "${dt_patch}"
            else
                echo "WARN: DT patch $(basename "${dt_patch}") did not apply cleanly to ${KERNEL_SRC}; skipping" >&2
            fi
        else
            echo "WARN: 'patch' not found; cannot apply $(basename "${dt_patch}")" >&2
        fi
    done
fi

echo "==> Configuring r8q arm64 kernel in ${KERNEL_SRC}"
if [ -n "${BASE_CONFIG:-}" ]; then
    if [ ! -f "${BASE_CONFIG}" ]; then
        echo "ERROR: BASE_CONFIG not found: ${BASE_CONFIG}" >&2
        exit 1
    fi
    cp "${BASE_CONFIG}" "${KERNEL_SRC}/.config"
    make -C "${KERNEL_SRC}" ${MAKE_ARGS} olddefconfig
else
    make -C "${KERNEL_SRC}" ${MAKE_ARGS} defconfig
    # Merge in-tree SM8250 / r8q fragments when building ben443/Linux-mainline-nethunter-pro
    for tree_frag in arch/arm64/configs/sm8250.config arch/arm64/configs/r8q.config; do
        if [ -f "${KERNEL_SRC}/${tree_frag}" ]; then
            echo "==> Merging in-tree fragment: ${tree_frag}"
            (
                cd "${KERNEL_SRC}"
                ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE:-}" \
                    sh scripts/kconfig/merge_config.sh -m .config "${tree_frag}"
            )
        fi
    done
fi

(
    cd "${KERNEL_SRC}"
    ARCH=arm64 CROSS_COMPILE="${CROSS_COMPILE:-}" \
        sh scripts/kconfig/merge_config.sh -m .config "${FRAGMENT}"
    # Clear any machine-local INITRAMFS_SOURCE inherited from device fragments
    if [ -x scripts/config ]; then
        ./scripts/config --file .config --set-str INITRAMFS_SOURCE ""
    fi
)
make -C "${KERNEL_SRC}" ${MAKE_ARGS} olddefconfig

# Verify critical r8q config options survived olddefconfig
for required in \
    "CONFIG_DRM_SIMPLEDRM=y" \
    "CONFIG_F2FS_FS=y" \
    "CONFIG_DM_CRYPT=y" \
    "CONFIG_SCSI_UFS_QCOM=" \
    "CONFIG_PHY_QCOM_QMP_UFS=" \
    "CONFIG_ZRAM="
do
    if ! grep -Eq "^${required}" "${KERNEL_SRC}/.config"; then
        echo "ERROR: expected kernel option matching '^${required}' was not enabled in .config" >&2
        exit 1
    fi
done

# Warn (non-fatal) if optional board-specific drivers are absent in the selected kernel tree
for optional in \
    "CONFIG_QCOM_INLINE_CRYPTO_ENGINE=" \
    "CONFIG_TOUCHSCREEN_FTS5CU56A=" \
    "CONFIG_TOUCHSCREEN_ZINITIX=" \
    "CONFIG_MFD_MAX77705=" \
    "CONFIG_CHARGER_MAX77705=" \
    "CONFIG_BATTERY_MAX17042="
do
    if ! grep -Eq "^${optional}" "${KERNEL_SRC}/.config"; then
        echo "WARN: optional r8q driver '${optional}' was not enabled (may not exist in this kernel tree)" >&2
    fi
done

echo "==> Building arm64 bindeb-pkg (jobs=${JOBS}, KDEB_PKGVERSION=${KDEB_PKGVERSION})"
make -C "${KERNEL_SRC}" ${MAKE_ARGS} -j"${JOBS}" \
    KDEB_PKGVERSION="${KDEB_PKGVERSION}" \
    LOCALVERSION="" \
    bindeb-pkg

KERNEL_RELEASE="$(make -s -C "${KERNEL_SRC}" ${MAKE_ARGS} LOCALVERSION="" kernelrelease)"
PARENT_DIR="$(dirname "${KERNEL_SRC}")"
IMAGE_DEB="${PARENT_DIR}/linux-image-${KERNEL_RELEASE}_${KDEB_PKGVERSION}_arm64.deb"
HEADERS_DEB="${PARENT_DIR}/linux-headers-${KERNEL_RELEASE}_${KDEB_PKGVERSION}_arm64.deb"

if [ ! -s "${IMAGE_DEB}" ] || [ ! -s "${HEADERS_DEB}" ]; then
    echo "ERROR: expected bindeb-pkg artifacts not found:" >&2
    echo "  ${IMAGE_DEB}" >&2
    echo "  ${HEADERS_DEB}" >&2
    exit 1
fi

BUILT_DTB="${KERNEL_SRC}/arch/arm64/boot/dts/qcom/sm8250-samsung-r8q.dtb"
if [ ! -s "${BUILT_DTB}" ]; then
    echo "==> Building qcom/sm8250-samsung-r8q.dtb"
    make -C "${KERNEL_SRC}" ${MAKE_ARGS} -j"${JOBS}" qcom/sm8250-samsung-r8q.dtb || true
fi

if [ -s "${BUILT_DTB}" ] && command -v dtc >/dev/null 2>&1; then
    echo "==> Verifying r8q DT display-fix markers in ${BUILT_DTB}"
    DTB_DTS="$(mktemp /tmp/r8q-dtb.XXXXXX.dts)"
    if dtc -I dtb -O dts -o "${DTB_DTS}" "${BUILT_DTB}" >/dev/null 2>&1; then
        for marker in "panel-info" "power-domains" "protected-clocks"; do
            if ! grep -q "${marker}" "${DTB_DTS}"; then
                echo "WARN: built r8q DTB is missing expected display-fix marker '${marker}'" >&2
            fi
        done
    else
        echo "WARN: dtc failed to decompile ${BUILT_DTB}; skipping DT marker check" >&2
    fi
    rm -f "${DTB_DTS}"
fi

if [ "${INSTALL_TO_REPO}" = "1" ]; then
    mkdir -p "${OUTPUT_DIR}"
    rm -f "${OUTPUT_DIR}"/linux-image-*_arm64.deb "${OUTPUT_DIR}"/linux-headers-*_arm64.deb
    cp -v "${IMAGE_DEB}" "${HEADERS_DEB}" "${OUTPUT_DIR}/"
    cp -v "${KERNEL_SRC}/.config" "${SCRIPT_DIR}/packages/config-${KERNEL_RELEASE}"
    if [ -s "${BUILT_DTB}" ]; then
        cp -v "${BUILT_DTB}" "${SCRIPT_DIR}/overlays/r8q/usr/lib/linux-image-qcom/qcom/sm8250-samsung-r8q.dtb"
    fi
    echo "==> Installed r8q kernel packages to ${OUTPUT_DIR}:"
    ls -lh "${OUTPUT_DIR}"/linux-image-*_arm64.deb "${OUTPUT_DIR}"/linux-headers-*_arm64.deb
fi
