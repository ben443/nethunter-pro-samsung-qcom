#!/bin/sh

set -eu

TARGET_ROOT="${GTS8WIFI_TARGET_ROOT:-}"
BLOB_DIR="${GTS8WIFI_BLOB_DIR:-${TARGET_ROOT}/srv/gts8wifi-blob}"
SKIP_INITRAMFS="${GTS8WIFI_SKIP_INITRAMFS:-0}"
KEEP_BLOB="${GTS8WIFI_KEEP_BLOB:-0}"

TMPDIR="${GTS8WIFI_TMPDIR:-/var/tmp}"
mkdir -p "${TMPDIR}"
export TMPDIR
WORKDIR="$(mktemp -d "${TMPDIR}/gts8wifi-kernel.XXXXXX")"
RESUME_CONF="${TARGET_ROOT}/etc/initramfs-tools/conf.d/resume"
RESUME_BACKUP=""
HAD_RESUME=0
MODIFIED_RESUME=0

cleanup() {
    if [ "${MODIFIED_RESUME}" -eq 1 ]; then
        if [ "${HAD_RESUME}" -eq 1 ] && [ -f "${RESUME_BACKUP}" ]; then
            mv "${RESUME_BACKUP}" "${RESUME_CONF}"
        else
            rm -f "${RESUME_CONF}" "${RESUME_BACKUP}"
        fi
    fi
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT INT TERM

RELEASE_FILE="${BLOB_DIR}/kernel.release"
KERNEL_ARCHIVE="${BLOB_DIR}/Image.7z"
MODULES_ARCHIVE="${BLOB_DIR}/kernel-modules.tar.gz"
DTB_NAME="sm8450-samsung-gts8wifi.dtb"
DTB_FILE="${BLOB_DIR}/${DTB_NAME}"

for required in "${RELEASE_FILE}" "${KERNEL_ARCHIVE}" "${MODULES_ARCHIVE}" "${DTB_FILE}"; do
    if [ ! -s "${required}" ]; then
        echo "ERROR: missing or empty gts8wifi blob artifact: ${required}" >&2
        exit 1
    fi
done

KERNEL_VERSION="$(tr -d '\r' < "${RELEASE_FILE}" | awk 'NF { print $1; exit }')"
case "${KERNEL_VERSION}" in
    ''|*/*|*..*)
        echo "ERROR: invalid kernel release string in ${RELEASE_FILE}: '${KERNEL_VERSION}'" >&2
        exit 1
        ;;
esac

SEVENZIP_BIN=""
for bin in 7zz 7z 7za 7zr; do
    if command -v "${bin}" >/dev/null 2>&1; then
        SEVENZIP_BIN="${bin}"
        break
    fi
done
if [ -z "${SEVENZIP_BIN}" ]; then
    echo "ERROR: no 7-Zip extractor (7zz/7z/7za/7zr) found to extract ${KERNEL_ARCHIVE}" >&2
    exit 1
fi

echo "INFO: extracting gts8wifi kernel (${KERNEL_VERSION}) from ${KERNEL_ARCHIVE}"
mkdir -p "${WORKDIR}/kernel"
"${SEVENZIP_BIN}" x -y "-o${WORKDIR}/kernel" "${KERNEL_ARCHIVE}" >/dev/null

EXTRACTED_IMAGE="${WORKDIR}/kernel/Image"
if [ ! -f "${EXTRACTED_IMAGE}" ]; then
    EXTRACTED_IMAGE="$(find "${WORKDIR}/kernel" -type f -name 'Image' | head -n 1 || true)"
fi
if [ -z "${EXTRACTED_IMAGE}" ] || [ ! -s "${EXTRACTED_IMAGE}" ]; then
    echo "ERROR: failed to locate extracted kernel Image inside ${KERNEL_ARCHIVE}" >&2
    exit 1
fi

if command -v file >/dev/null 2>&1; then
    IMAGE_TYPE="$(file -b "${EXTRACTED_IMAGE}" 2>/dev/null || true)"
    case "${IMAGE_TYPE}" in
        *"Linux kernel ARM64 boot executable Image"*)
            ;;
        *)
            echo "ERROR: extracted kernel Image has unexpected format: ${IMAGE_TYPE}" >&2
            exit 1
            ;;
    esac
fi

if ! grep -aFq "Linux version ${KERNEL_VERSION} " "${EXTRACTED_IMAGE}"; then
    echo "ERROR: extracted kernel Image does not match kernel.release '${KERNEL_VERSION}'" >&2
    exit 1
fi

# Purge any stale kernel/initrd/module trees from other versions so uniLoader,
# bootloader.sh, and rootfs /lib/modules always stay pinned to KERNEL_VERSION.
for stale_boot in "${TARGET_ROOT}"/boot/vmlinuz-* "${TARGET_ROOT}"/boot/initrd.img-* "${TARGET_ROOT}"/boot/initramfs-*.img; do
    [ -e "${stale_boot}" ] || [ -L "${stale_boot}" ] || continue
    case "$(basename "${stale_boot}")" in
        "vmlinuz-${KERNEL_VERSION}"|"initrd.img-${KERNEL_VERSION}"|"initramfs-${KERNEL_VERSION}.img") ;;
        *) rm -f "${stale_boot}" ;;
    esac
done
for stale_imgdir in "${TARGET_ROOT}"/usr/lib/linux-image-*; do
    [ -d "${stale_imgdir}" ] || continue
    case "$(basename "${stale_imgdir}")" in
        "linux-image-${KERNEL_VERSION}"|"linux-image-qcom") ;;
        *) rm -rf "${stale_imgdir}" ;;
    esac
done

install -D -m 0644 "${EXTRACTED_IMAGE}" "${TARGET_ROOT}/usr/lib/linux-image-${KERNEL_VERSION}/Image"
install -D -m 0644 "${EXTRACTED_IMAGE}" "${TARGET_ROOT}/boot/vmlinuz-${KERNEL_VERSION}"
ln -sfn "boot/vmlinuz-${KERNEL_VERSION}" "${TARGET_ROOT}/vmlinuz"

echo "INFO: installing gts8wifi DTB ${DTB_NAME}"
install -D -m 0644 "${DTB_FILE}" "${TARGET_ROOT}/usr/lib/linux-image-${KERNEL_VERSION}/qcom/${DTB_NAME}"
install -D -m 0644 "${DTB_FILE}" "${TARGET_ROOT}/usr/lib/linux-image-qcom/qcom/${DTB_NAME}"

echo "INFO: injecting gts8wifi kernel modules for ${KERNEL_VERSION}"
mkdir -p "${WORKDIR}/modules"
tar --no-same-owner -xzf "${MODULES_ARCHIVE}" -C "${WORKDIR}/modules"

MODULES_SRC=""
for candidate in \
    "${WORKDIR}/modules/lib/modules/${KERNEL_VERSION}" \
    "${WORKDIR}/modules/usr/lib/modules/${KERNEL_VERSION}" \
    "${WORKDIR}/modules/modules/${KERNEL_VERSION}" \
    "${WORKDIR}/modules/${KERNEL_VERSION}"
do
    if [ -d "${candidate}" ]; then
        MODULES_SRC="${candidate}"
        break
    fi
done
if [ -z "${MODULES_SRC}" ]; then
    echo "ERROR: unable to locate modules directory for ${KERNEL_VERSION} in ${MODULES_ARCHIVE}" >&2
    exit 1
fi

# Preserve usrmerge layout: when /lib is a symlink to usr/lib, write directly
# into /usr/lib/modules/<version> so /lib is never replaced with a directory.
MODULES_BASE="${TARGET_ROOT}/lib/modules"
if [ -L "${TARGET_ROOT}/lib" ]; then
    MODULES_BASE="${TARGET_ROOT}/usr/lib/modules"
fi
mkdir -p "${MODULES_BASE}"
for stale_moddir in "${MODULES_BASE}"/*; do
    [ -d "${stale_moddir}" ] || continue
    if [ "$(basename "${stale_moddir}")" != "${KERNEL_VERSION}" ]; then
        rm -rf "${stale_moddir}"
    fi
done
MODULES_DEST="${MODULES_BASE}/${KERNEL_VERSION}"
rm -rf "${MODULES_DEST}"
cp -a "${MODULES_SRC}" "${MODULES_DEST}"

if [ "$(id -u)" -eq 0 ]; then
    chown -R 0:0 "${MODULES_DEST}"
fi

# Verify DRM MSM is built into the kernel Image (not a loadable msm.ko module)
if [ ! -f "${MODULES_DEST}/modules.builtin" ] || ! grep -Fq "drivers/gpu/drm/msm/msm.ko" "${MODULES_DEST}/modules.builtin"; then
    echo "ERROR: gts8wifi kernel must have DRM MSM built-in (drivers/gpu/drm/msm/msm.ko missing from modules.builtin)" >&2
    exit 1
fi
if [ -f "${MODULES_DEST}/kernel/drivers/gpu/drm/msm/msm.ko" ]; then
    echo "ERROR: unexpected loadable msm.ko found in ${MODULES_DEST}; DRM MSM must be built-in" >&2
    exit 1
fi

# Verify touchscreen driver exists (built-in or matching vermagic .ko)
TOUCH_KO="${MODULES_DEST}/kernel/drivers/input/touchscreen/novatek-nvt-ts.ko"
if [ -f "${TOUCH_KO}" ]; then
    if ! grep -aFq "vermagic=${KERNEL_VERSION} " "${TOUCH_KO}"; then
        echo "ERROR: module vermagic mismatch in ${TOUCH_KO} (expected ${KERNEL_VERSION})" >&2
        exit 1
    fi
elif ! grep -Fq "drivers/input/touchscreen/novatek-nvt-ts.ko" "${MODULES_DEST}/modules.builtin"; then
    echo "ERROR: gts8wifi touchscreen driver novatek-nvt-ts is neither built-in nor present as ${TOUCH_KO}" >&2
    exit 1
fi

# Sanity-check any sample .ko module's vermagic against the installed kernel Image
SAMPLE_KO="$(find "${MODULES_DEST}/kernel" -type f -name '*.ko' 2>/dev/null | head -n 1 || true)"
if [ -n "${SAMPLE_KO}" ] && ! grep -aFq "vermagic=${KERNEL_VERSION} " "${SAMPLE_KO}"; then
    echo "ERROR: module vermagic mismatch in ${SAMPLE_KO} (expected ${KERNEL_VERSION})" >&2
    exit 1
fi

if command -v depmod >/dev/null 2>&1; then
    if [ -n "${TARGET_ROOT}" ]; then
        depmod -b "${TARGET_ROOT}" -a "${KERNEL_VERSION}"
    else
        depmod -a "${KERNEL_VERSION}"
    fi
fi

if [ "${SKIP_INITRAMFS}" != "1" ]; then
    if ! command -v update-initramfs >/dev/null 2>&1; then
        echo "ERROR: update-initramfs is required to generate gts8wifi initramfs" >&2
        exit 1
    fi

    mkdir -p "$(dirname "${RESUME_CONF}")"
    if [ -f "${RESUME_CONF}" ]; then
        RESUME_BACKUP="$(mktemp "${WORKDIR}/resume.XXXXXX")"
        cp "${RESUME_CONF}" "${RESUME_BACKUP}"
        HAD_RESUME=1
    fi
    echo "RESUME=none" > "${RESUME_CONF}"
    MODIFIED_RESUME=1

    INITRD_PATH="${TARGET_ROOT}/boot/initrd.img-${KERNEL_VERSION}"
    if [ -f "${INITRD_PATH}" ]; then
        update-initramfs -u -k "${KERNEL_VERSION}"
    else
        update-initramfs -c -k "${KERNEL_VERSION}"
    fi
    if [ ! -s "${INITRD_PATH}" ]; then
        echo "ERROR: update-initramfs did not produce ${INITRD_PATH}" >&2
        exit 1
    fi
    ln -sfn "boot/initrd.img-${KERNEL_VERSION}" "${TARGET_ROOT}/initrd.img"
fi

if [ "${KEEP_BLOB}" != "1" ] && [ "${BLOB_DIR}" = "${TARGET_ROOT}/srv/gts8wifi-blob" ]; then
    rm -rf "${BLOB_DIR}"
fi
