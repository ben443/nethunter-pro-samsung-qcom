#!/bin/sh

# Build an optimized arm64 Linux kernel Image, DTB, and modules tarball for
# Samsung Galaxy Tab S8 Wi-Fi (gts8wifi / SM-X700, SM8450) and stage them into
# devices/qcom/blob/gts8wifi/ for the NetHunter Pro debos build.
#
# Usage:
#   KERNEL_SRC=/path/to/linux-sm8450 sh devices/qcom/build-kernel-gts8wifi.sh
#
# Optional environment variables:
#   BASE_CONFIG      Base .config to start from (default: arm64 defconfig + in-tree sm8450/gts8wifi configs)
#   DEFCONFIG        Device defconfig/fragment to merge (default: devices/qcom/kernel/gts8wifi_defconfig)
#   CROSS_COMPILE    Cross-compiler prefix (auto-set to aarch64-linux-gnu- on non-arm64 hosts)
#   JOBS             Parallel build jobs (default: nproc)
#   OUTPUT_DIR       Destination blob dir (default: devices/qcom/blob/gts8wifi)
#   INSTALL_TO_REPO  Set to 1 (default) to write Image.7z, kernel-modules.tar.gz, kernel.release, and DTB

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"

if [ -z "${KERNEL_SRC:-}" ]; then
    echo "ERROR: set KERNEL_SRC to an SM8450 mainline Linux kernel source tree" >&2
    exit 1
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

OUTPUT_DIR="${OUTPUT_DIR:-${SCRIPT_DIR}/blob/gts8wifi}"
case "${OUTPUT_DIR}" in
    /*) ;;
    *) OUTPUT_DIR="${PWD}/${OUTPUT_DIR}" ;;
esac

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
    "CONFIG_SCSI_UFS_QCOM=y" \
    "CONFIG_PHY_QCOM_QMP_UFS=y" \
    "CONFIG_EXT4_FS=y" \
    "CONFIG_F2FS_FS=y" \
    "CONFIG_TOUCHSCREEN_NOVATEK_NVT_TS="
do
    if ! grep -Eq "^${required}" "${KERNEL_SRC}/.config"; then
        echo "ERROR: expected kernel option matching '^${required}' was not enabled in .config" >&2
        exit 1
    fi
done

for forbidden in \
    "CONFIG_CRYPTO_DEV_QCE=" \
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

if [ "${INSTALL_TO_REPO}" = "1" ]; then
    MOD_STAGE="$(mktemp -d /tmp/gts8wifi-mods.XXXXXX)"
    trap 'rm -rf "${MOD_STAGE}"' EXIT

    make -C "${KERNEL_SRC}" ${MAKE_ARGS} INSTALL_MOD_PATH="${MOD_STAGE}" INSTALL_MOD_STRIP=1 modules_install
    rm -f "${MOD_STAGE}/lib/modules/${KERNEL_RELEASE}/build" "${MOD_STAGE}/lib/modules/${KERNEL_RELEASE}/source"

    mkdir -p "${OUTPUT_DIR}"
    rm -f "${OUTPUT_DIR}/Image.7z" "${OUTPUT_DIR}/kernel-modules.tar.gz"
    (
        cd "$(dirname "${BUILT_IMAGE}")"
        "${SEVENZIP_BIN}" a -t7z -m0=lzma2 -mx=9 "${OUTPUT_DIR}/Image.7z" Image >/dev/null
    )
    tar --owner=0 --group=0 -czf "${OUTPUT_DIR}/kernel-modules.tar.gz" -C "${MOD_STAGE}" lib/modules
    cp "${BUILT_DTB}" "${OUTPUT_DIR}/sm8450-samsung-gts8wifi.dtb"
    printf '%s\n' "${KERNEL_RELEASE}" > "${OUTPUT_DIR}/kernel.release"

    echo "==> Installed gts8wifi kernel blobs (${KERNEL_RELEASE}) to ${OUTPUT_DIR}:"
    ls -lh "${OUTPUT_DIR}/Image.7z" "${OUTPUT_DIR}/kernel-modules.tar.gz" "${OUTPUT_DIR}/sm8450-samsung-gts8wifi.dtb" "${OUTPUT_DIR}/kernel.release"
fi
