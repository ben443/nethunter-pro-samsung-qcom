#!/bin/sh

# Build an optimized arm64 Linux kernel Image, DTB, and modules tarball for
# Samsung Galaxy Tab S8 Wi-Fi (gts8wifi / SM-X700, SM8450) and stage them into
# devices/qcom/blob/gts8wifi/ for the NetHunter Pro debos build.
#
# Usage:
#   KERNEL_SRC=/path/to/linux-sm8450 sh devices/qcom/build-kernel-gts8wifi.sh
#   # Or auto-fetch the pinned upstream sm8450-mainline commit:
#   FETCH_KERNEL=1 sh devices/qcom/build-kernel-gts8wifi.sh
#
# Optional environment variables:
#   FETCH_KERNEL     Set to 1 to download pinned sm8450-mainline/linux into WORK_DIR when KERNEL_SRC is unset
#   KERNEL_COMMIT    Pinned sm8450-mainline/linux commit (default: bf1d29fced6e156dd6090a9b6600a8c44259c114)
#   WORK_DIR         Download/extract cache dir when FETCH_KERNEL=1 (default: /tmp/gts8wifi-kernel-src)
#   BASE_CONFIG      Base .config to start from (default: arm64 defconfig + in-tree sm8450/gts8wifi configs)
#   DEFCONFIG        Device defconfig/fragment to merge (default: devices/qcom/kernel/gts8wifi_defconfig)
#   APPLY_PATCHES    Set to 1 (default) to apply devices/qcom/kernel/patches/gts8wifi/*.patch before building
#   PATCH_DIR        Directory of gts8wifi kernel patches (default: devices/qcom/kernel/patches/gts8wifi)
#   STRICT_PATCHES   Set to 1 to fail immediately if any patch fails to apply (default: 0, warn and continue)
#   CROSS_COMPILE    Cross-compiler prefix (auto-set to aarch64-linux-gnu- on non-arm64 hosts)
#   JOBS             Parallel build jobs (default: nproc)
#   OUTPUT_DIR       Destination blob dir (default: devices/qcom/blob/gts8wifi)
#   INSTALL_TO_REPO  Set to 1 (default) to write Image.7z, kernel-modules.tar.gz, kernel.release, and DTB

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
KERNEL_COMMIT="${KERNEL_COMMIT:-bf1d29fced6e156dd6090a9b6600a8c44259c114}"
WORK_DIR="${WORK_DIR:-/tmp/gts8wifi-kernel-src}"

if [ -z "${KERNEL_SRC:-}" ]; then
    if [ "${FETCH_KERNEL:-0}" = "1" ]; then
        mkdir -p "${WORK_DIR}"
        TARBALL="${WORK_DIR}/linux-${KERNEL_COMMIT}.tar.gz"
        KERNEL_SRC="${WORK_DIR}/linux-${KERNEL_COMMIT}"
        if [ ! -d "${KERNEL_SRC}" ]; then
            if [ ! -s "${TARBALL}" ]; then
                echo "==> Fetching sm8450-mainline/linux@${KERNEL_COMMIT}"
                curl -fL --retry 5 --retry-delay 10 -o "${TARBALL}" \
                    "https://github.com/sm8450-mainline/linux/archive/${KERNEL_COMMIT}.tar.gz"
            fi
            tar -C "${WORK_DIR}" -xzf "${TARBALL}"
        fi
    else
        echo "ERROR: set KERNEL_SRC to an SM8450 mainline Linux kernel source tree (or set FETCH_KERNEL=1)" >&2
        exit 1
    fi
fi
if [ ! -f "${KERNEL_SRC}/Makefile" ] || [ ! -f "${KERNEL_SRC}/scripts/kconfig/merge_config.sh" ]; then
    echo "ERROR: KERNEL_SRC does not look like a Linux kernel source tree: ${KERNEL_SRC}" >&2
    exit 1
fi
KERNEL_SRC="$(CDPATH='' cd -- "${KERNEL_SRC}" && pwd)"

DEFCONFIG="${DEFCONFIG:-${SCRIPT_DIR}/kernel/gts8wifi_defconfig}"
if [ ! -s "${DEFCONFIG}" ]; then
    echo "ERROR: gts8wifi defconfig not found: ${DEFCONFIG}" >&2
    exit 1
fi
case "${DEFCONFIG}" in
    /*) ;;
    *) DEFCONFIG="${PWD}/${DEFCONFIG}" ;;
esac

PATCH_DIR="${PATCH_DIR:-${SCRIPT_DIR}/kernel/patches/gts8wifi}"
case "${PATCH_DIR}" in
    /*) ;;
    *) PATCH_DIR="${PWD}/${PATCH_DIR}" ;;
esac

OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/blob/gts8wifi}"
case "${OUTPUT_DIR}" in
    /*) ;;
    *) OUTPUT_DIR="${PWD}/${OUTPUT_DIR}" ;;
esac

APPLY_PATCHES="${APPLY_PATCHES:-1}"
STRICT_PATCHES="${STRICT_PATCHES:-0}"
INSTALL_TO_REPO="${INSTALL_TO_REPO:-1}"
JOBS="${JOBS:-$(nproc 2>/dev/null || echo 4)}"

HOST_ARCH="$(uname -m)"
if [ -z "${CROSS_COMPILE:-}" ] && [ "${HOST_ARCH}" != "aarch64" ] && [ "${HOST_ARCH}" != "arm64" ]; then
    CROSS_COMPILE="aarch64-linux-gnu-"
fi

MAKE_ARGS="ARCH=arm64"
if [ -n "${CROSS_COMPILE:-}" ]; then
    MAKE_ARGS="${MAKE_ARGS} CROSS_COMPILE=${CROSS_COMPILE}"
fi

SEVENZIP_BIN=""
for bin in 7zz 7z 7za 7zr; do
    if command -v "${bin}" >/dev/null 2>&1; then
        SEVENZIP_BIN="${bin}"
        break
    fi
done
if [ "${INSTALL_TO_REPO}" = "1" ] && [ -z "${SEVENZIP_BIN}" ]; then
    echo "ERROR: 7z/7zz is required to compress Image into Image.7z" >&2
    exit 1
fi

if [ "${APPLY_PATCHES}" = "1" ] && [ -d "${PATCH_DIR}" ]; then
    if ! command -v patch >/dev/null 2>&1; then
        echo "ERROR: 'patch' is required to apply gts8wifi patches from ${PATCH_DIR}" >&2
        exit 1
    fi
    for kpatch in "${PATCH_DIR}"/*.patch; do
        [ -f "${kpatch}" ] || continue
        patch_name="$(basename "${kpatch}")"
        if patch -d "${KERNEL_SRC}" -p1 -R --dry-run --batch --force < "${kpatch}" >/dev/null 2>&1; then
            echo "==> Patch already applied; skipping ${patch_name}"
        elif patch -d "${KERNEL_SRC}" -p1 --dry-run --batch --forward < "${kpatch}" >/dev/null 2>&1; then
            echo "==> Applying gts8wifi patch: ${patch_name}"
            patch -d "${KERNEL_SRC}" -p1 --batch --forward < "${kpatch}"
        else
            if [ "${STRICT_PATCHES}" = "1" ]; then
                echo "ERROR: gts8wifi patch ${patch_name} failed to apply cleanly to ${KERNEL_SRC}" >&2
                exit 1
            fi
            echo "WARN: gts8wifi patch ${patch_name} did not apply cleanly to ${KERNEL_SRC}; skipping" >&2
        fi
    done
fi

echo "==> Configuring gts8wifi SM8450 arm64 kernel in ${KERNEL_SRC}"
if [ -n "${BASE_CONFIG:-}" ]; then
    if [ ! -f "${BASE_CONFIG}" ]; then
        echo "ERROR: BASE_CONFIG not found: ${BASE_CONFIG}" >&2
        exit 1
    fi
    cp "${BASE_CONFIG}" "${KERNEL_SRC}/.config"
    make -C "${KERNEL_SRC}" ${MAKE_ARGS} olddefconfig
else
    make -C "${KERNEL_SRC}" ${MAKE_ARGS} defconfig
    for tree_frag in arch/arm64/configs/sm8450.config arch/arm64/configs/gts8wifi.config; do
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
        sh scripts/kconfig/merge_config.sh -m .config "${DEFCONFIG}"
    if [ -x scripts/config ]; then
        ./scripts/config --file .config --set-str INITRAMFS_SOURCE ""
    fi
)
make -C "${KERNEL_SRC}" ${MAKE_ARGS} olddefconfig

for required in \
    "CONFIG_ARCH_QCOM=y" \
    "CONFIG_DRM_SIMPLEDRM=y" \
    "CONFIG_DRM_MSM=y" \
    "CONFIG_DRM_MSM_DPU=y" \
    "CONFIG_DRM_MSM_DSI=y" \
    "CONFIG_DRM_PANEL_NOVATEK_NT36523=y" \
    "CONFIG_SCSI_UFS_QCOM=y" \
    "CONFIG_PHY_QCOM_QMP_UFS=y" \
    "CONFIG_EXT4_FS=y" \
    "CONFIG_F2FS_FS=y" \
    "CONFIG_F2FS_FS_COMPRESSION=y" \
    "CONFIG_F2FS_FS_LZ4=y" \
    "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS=" \
    "CONFIG_BATTERY_MAX17042=" \
    "CONFIG_REGULATOR_USERSPACE_CONSUMER=" \
    "CONFIG_PINCTRL_SM8450_LPASS_LPI="
do
    if ! grep -Eq "^${required}" "${KERNEL_SRC}/.config"; then
        echo "ERROR: expected kernel option matching '^${required}' was not enabled in .config" >&2
        exit 1
    fi
done

for pmos_driver in \
    "CONFIG_MAX77705_CHARGER_MONITOR=" \
    "CONFIG_SM5440_CHARGER_MONITOR=" \
    "CONFIG_TYPEC_MUX_PS5169="
do
    if ! grep -Eq "^${pmos_driver}" "${KERNEL_SRC}/.config"; then
        echo "WARN: pmos gts8wifi driver '${pmos_driver}' not enabled (ensure patches 0009/0014 applied)" >&2
    fi
done

for forbidden in \
    "CONFIG_CRYPTO_DEV_QCE=" \
    "CONFIG_CRYPTO_DEV_QCOM_RNG=" \
    "CONFIG_HW_RANDOM_QCOM="
do
    if grep -Eq "^${forbidden}" "${KERNEL_SRC}/.config"; then
        echo "ERROR: TrustZone-unsafe option '${forbidden}' must stay disabled for gts8wifi" >&2
        exit 1
    fi
done

echo "==> Building Image, modules, and qcom/sm8450-samsung-gts8wifi.dtb (jobs=${JOBS})"
make -C "${KERNEL_SRC}" ${MAKE_ARGS} -j"${JOBS}" Image modules qcom/sm8450-samsung-gts8wifi.dtb

KERNEL_RELEASE="$(make -s -C "${KERNEL_SRC}" ${MAKE_ARGS} kernelrelease)"
BUILT_IMAGE="${KERNEL_SRC}/arch/arm64/boot/Image"
BUILT_DTB="${KERNEL_SRC}/arch/arm64/boot/dts/qcom/sm8450-samsung-gts8wifi.dtb"

if [ ! -s "${BUILT_IMAGE}" ] || [ ! -s "${BUILT_DTB}" ]; then
    echo "ERROR: expected build outputs Image or sm8450-samsung-gts8wifi.dtb missing" >&2
    exit 1
fi

IMAGE_BYTES="$(wc -c < "${BUILT_IMAGE}" | tr -d '[:space:]')"
MAX_UNILOADER_IMAGE_BYTES=44040192
if [ "${IMAGE_BYTES}" -ge "${MAX_UNILOADER_IMAGE_BYTES}" ]; then
    echo "ERROR: built Image (${IMAGE_BYTES} bytes) exceeds uniLoader limit (${MAX_UNILOADER_IMAGE_BYTES} bytes)" >&2
    exit 1
fi

if [ "${INSTALL_TO_REPO}" = "1" ]; then
    MOD_STAGE="$(mktemp -d /tmp/gts8wifi-mods.XXXXXX)"
    trap 'rm -rf "${MOD_STAGE}"' EXIT

    make -C "${KERNEL_SRC}" ${MAKE_ARGS} INSTALL_MOD_PATH="${MOD_STAGE}" INSTALL_MOD_STRIP=1 modules_install
    rm -f "${MOD_STAGE}/lib/modules/${KERNEL_RELEASE}/build" "${MOD_STAGE}/lib/modules/${KERNEL_RELEASE}/source"
    if [ ! -s "${MOD_STAGE}/lib/modules/${KERNEL_RELEASE}/modules.dep" ] && command -v depmod >/dev/null 2>&1; then
        depmod -b "${MOD_STAGE}" -a "${KERNEL_RELEASE}"
    fi

    mkdir -p "${OUTPUT_DIR}"
    rm -f "${OUTPUT_DIR}/Image.7z" "${OUTPUT_DIR}/kernel-modules.tar.gz"
    (
        cd "$(dirname "${BUILT_IMAGE}")"
        "${SEVENZIP_BIN}" a -t7z -m0=lzma2 -mx=9 "${OUTPUT_DIR}/Image.7z" Image >/dev/null
    )
    tar --owner=0 --group=0 -czf "${OUTPUT_DIR}/kernel-modules.tar.gz" -C "${MOD_STAGE}" lib/modules
    if [ "${INSTALL_DTB:-1}" = "1" ]; then
        cp "${BUILT_DTB}" "${OUTPUT_DIR}/sm8450-samsung-gts8wifi.dtb"
    fi
    printf '%s\n' "${KERNEL_RELEASE}" > "${OUTPUT_DIR}/kernel.release"

    echo "==> Installed gts8wifi kernel blobs (${KERNEL_RELEASE}, Image=${IMAGE_BYTES} bytes) to ${OUTPUT_DIR}:"
    ls -lh "${OUTPUT_DIR}/Image.7z" "${OUTPUT_DIR}/kernel-modules.tar.gz" "${OUTPUT_DIR}/sm8450-samsung-gts8wifi.dtb" "${OUTPUT_DIR}/kernel.release"
fi
