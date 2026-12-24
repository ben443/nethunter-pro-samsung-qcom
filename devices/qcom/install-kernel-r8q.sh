#!/bin/sh

set -eu

SCRIPT_DIR="$(CDPATH='' cd -- "$(dirname -- "$0")" && pwd)"
TARGET_ROOT="${R8Q_TARGET_ROOT:-}"
DEBS_DIR="${R8Q_DEBS_DIR:-${TARGET_ROOT}/srv/r8q-debs}"
DTB_NAME="sm8250-samsung-r8q.dtb"
DTB_FILE="${R8Q_DTB_FILE:-}"
SKIP_INITRAMFS="${R8Q_SKIP_INITRAMFS:-0}"
KEEP_DEBS="${R8Q_KEEP_DEBS:-0}"

TMPDIR="${R8Q_TMPDIR:-/var/tmp}"
mkdir -p "${TMPDIR}"
export TMPDIR
WORKDIR="$(mktemp -d "${TMPDIR}/r8q-kernel.XXXXXX")"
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

IMAGE_DEB="$(find "${DEBS_DIR}" -maxdepth 1 -type f -name 'linux-image-*.deb' 2>/dev/null | sort | tail -n 1 || true)"
if [ -z "${IMAGE_DEB}" ] || [ ! -s "${IMAGE_DEB}" ]; then
    echo "ERROR: missing r8q linux-image .deb in ${DEBS_DIR}" >&2
    exit 1
fi

if [ -z "${DTB_FILE}" ]; then
    for candidate in \
        "${SCRIPT_DIR}/${DTB_NAME}" \
        "${TARGET_ROOT}/usr/lib/linux-image-qcom/qcom/${DTB_NAME}" \
        "${SCRIPT_DIR}/overlays/r8q/usr/lib/linux-image-qcom/qcom/${DTB_NAME}"
    do
        if [ -s "${candidate}" ]; then
            DTB_FILE="${candidate}"
            break
        fi
    done
fi
if [ -z "${DTB_FILE}" ] || [ ! -s "${DTB_FILE}" ]; then
    echo "ERROR: premade r8q DTB ${DTB_NAME} not found" >&2
    exit 1
fi

echo "INFO: extracting r8q kernel and modules from $(basename "${IMAGE_DEB}")"
mkdir -p "${WORKDIR}/pkg"
dpkg-deb --fsys-tarfile "${IMAGE_DEB}" \
    | tar -x -C "${WORKDIR}/pkg" --exclude='./usr/lib/linux-image-*' --exclude='./usr/share/doc/*'

VMLINUZ_SRC="$(find "${WORKDIR}/pkg/boot" -maxdepth 1 -type f -name 'vmlinuz-*' 2>/dev/null | sort | tail -n 1 || true)"
if [ -z "${VMLINUZ_SRC}" ] || [ ! -s "${VMLINUZ_SRC}" ]; then
    echo "ERROR: no /boot/vmlinuz-* found inside ${IMAGE_DEB}" >&2
    exit 1
fi

KERNEL_VERSION="$(basename "${VMLINUZ_SRC}")"
KERNEL_VERSION="${KERNEL_VERSION#vmlinuz-}"
case "${KERNEL_VERSION}" in
    ''|*/*|*..*)
        echo "ERROR: invalid r8q kernel release string: '${KERNEL_VERSION}'" >&2
        exit 1
        ;;
esac

RAW_IMAGE="${WORKDIR}/Image"
if gzip -t "${VMLINUZ_SRC}" >/dev/null 2>&1; then
    gzip -dc "${VMLINUZ_SRC}" > "${RAW_IMAGE}"
elif command -v file >/dev/null 2>&1; then
    VMLINUZ_TYPE="$(file -b "${VMLINUZ_SRC}" 2>/dev/null || true)"
    case "${VMLINUZ_TYPE}" in
        *"Linux kernel ARM64 boot executable Image"*)
            cp "${VMLINUZ_SRC}" "${RAW_IMAGE}"
            ;;
        *"XZ compressed"*)
            xzcat "${VMLINUZ_SRC}" > "${RAW_IMAGE}"
            ;;
        *"Zstandard compressed"*)
            zstd -dc "${VMLINUZ_SRC}" > "${RAW_IMAGE}"
            ;;
        *)
            echo "ERROR: unsupported r8q kernel format: ${VMLINUZ_TYPE}" >&2
            exit 1
            ;;
    esac
else
    cp "${VMLINUZ_SRC}" "${RAW_IMAGE}"
fi

if [ ! -s "${RAW_IMAGE}" ]; then
    echo "ERROR: extracted raw ARM64 Image is empty" >&2
    exit 1
fi

ARM64_MAGIC="$(dd if="${RAW_IMAGE}" bs=1 skip=56 count=4 2>/dev/null | od -An -tx1 | tr -d ' \n')"
if [ "${ARM64_MAGIC}" != "41524d64" ]; then
    echo "ERROR: extracted r8q kernel Image lacks ARM64 magic at 0x38 (got ${ARM64_MAGIC})" >&2
    exit 1
fi

echo "INFO: installing r8q kernel (${KERNEL_VERSION})"
install -D -m 0644 "${RAW_IMAGE}" "${TARGET_ROOT}/usr/lib/linux-image-${KERNEL_VERSION}/Image"
install -D -m 0644 "${VMLINUZ_SRC}" "${TARGET_ROOT}/boot/vmlinuz-${KERNEL_VERSION}"
ln -sfn "boot/vmlinuz-${KERNEL_VERSION}" "${TARGET_ROOT}/vmlinuz"

for meta in "config-${KERNEL_VERSION}" "System.map-${KERNEL_VERSION}"; do
    if [ -f "${WORKDIR}/pkg/boot/${meta}" ]; then
        install -D -m 0644 "${WORKDIR}/pkg/boot/${meta}" "${TARGET_ROOT}/boot/${meta}"
    fi
done

echo "INFO: installing premade r8q DTB ${DTB_NAME}"
install -D -m 0644 "${DTB_FILE}" "${TARGET_ROOT}/usr/lib/linux-image-${KERNEL_VERSION}/qcom/${DTB_NAME}"
install -D -m 0644 "${DTB_FILE}" "${TARGET_ROOT}/usr/lib/linux-image-qcom/qcom/${DTB_NAME}"

echo "INFO: injecting r8q kernel modules for ${KERNEL_VERSION}"
MODULES_SRC=""
for candidate in \
    "${WORKDIR}/pkg/usr/lib/modules/${KERNEL_VERSION}" \
    "${WORKDIR}/pkg/lib/modules/${KERNEL_VERSION}"
do
    if [ -d "${candidate}" ]; then
        MODULES_SRC="${candidate}"
        break
    fi
done
if [ -z "${MODULES_SRC}" ]; then
    echo "ERROR: unable to locate modules directory for ${KERNEL_VERSION} in ${IMAGE_DEB}" >&2
    exit 1
fi

# Preserve usrmerge layout: when /lib is a symlink to usr/lib, write directly
# into /usr/lib/modules/<version> so /lib is never replaced with a directory.
MODULES_BASE="${TARGET_ROOT}/lib/modules"
if [ -L "${TARGET_ROOT}/lib" ]; then
    MODULES_BASE="${TARGET_ROOT}/usr/lib/modules"
fi
MODULES_DEST="${MODULES_BASE}/${KERNEL_VERSION}"
rm -rf "${MODULES_DEST}"
mkdir -p "${MODULES_BASE}"
mv "${MODULES_SRC}" "${MODULES_DEST}"
rm -rf "${WORKDIR}/pkg" "${RAW_IMAGE}"

if [ "$(id -u)" -eq 0 ]; then
    chown -R 0:0 "${MODULES_DEST}"
fi

if command -v depmod >/dev/null 2>&1; then
    if [ -n "${TARGET_ROOT}" ]; then
        depmod -b "${TARGET_ROOT}" -a "${KERNEL_VERSION}"
    else
        depmod -a "${KERNEL_VERSION}"
    fi
fi

# Install optional linux-headers .deb inside live chroot builds
if [ -z "${TARGET_ROOT}" ] && [ "$(id -u)" -eq 0 ]; then
    HEADERS_DEB="$(find "${DEBS_DIR}" -maxdepth 1 -type f -name 'linux-headers-*.deb' 2>/dev/null | sort | tail -n 1 || true)"
    if [ -n "${HEADERS_DEB}" ] && [ -s "${HEADERS_DEB}" ]; then
        echo "INFO: installing $(basename "${HEADERS_DEB}")"
        dpkg -i "${HEADERS_DEB}" || true
    fi
fi

if [ "${SKIP_INITRAMFS}" != "1" ]; then
    if ! command -v update-initramfs >/dev/null 2>&1; then
        echo "ERROR: update-initramfs is required to generate r8q initramfs" >&2
        exit 1
    fi

    REQUIRED_MODULES="ufs-qcom qcom_ice phy-qcom-qmp-ufs phy-qcom-snps-femto-v2"
    MODULAR_REQUIRED=""
    if command -v modinfo >/dev/null 2>&1; then
        for module in ${REQUIRED_MODULES}; do
            if [ -n "${TARGET_ROOT}" ]; then
                mod_file="$(modinfo -b "${TARGET_ROOT}" -F filename -k "${KERNEL_VERSION}" "${module}" 2>/dev/null || true)"
            else
                mod_file="$(modinfo -F filename -k "${KERNEL_VERSION}" "${module}" 2>/dev/null || true)"
            fi
            if [ -z "${mod_file}" ]; then
                echo "ERROR: required r8q driver ${module} is neither built-in nor a module for ${KERNEL_VERSION}" >&2
                exit 1
            fi
            case "${mod_file}" in
                "(builtin)"|builtin)
                    echo "INFO: r8q driver ${module} is built-in for ${KERNEL_VERSION}"
                    ;;
                *)
                    MODULAR_REQUIRED="${MODULAR_REQUIRED} ${module}"
                    ;;
            esac
        done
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

    if [ -z "${TARGET_ROOT}" ]; then
        if ! command -v lsinitramfs >/dev/null 2>&1; then
            echo "ERROR: lsinitramfs is required to verify generated r8q initramfs" >&2
            exit 1
        fi
        initrd_contents="$(lsinitramfs "${INITRD_PATH}")"
        for module in ${MODULAR_REQUIRED}; do
            if ! printf '%s\n' "${initrd_contents}" | grep -Eq "/${module}[.]ko([.][[:alnum:]]+)?$"; then
                echo "ERROR: generated r8q initramfs is missing required module ${module}" >&2
                exit 1
            fi
        done
        if ! gzip -t "${INITRD_PATH}" >/dev/null 2>&1; then
            echo "ERROR: generated r8q initramfs ${INITRD_PATH} is not gzip-compressed (check COMPRESS=gzip)" >&2
            exit 1
        fi
        cpio_magic="$(gzip -dc "${INITRD_PATH}" 2>/dev/null | dd bs=1 count=6 2>/dev/null | od -An -tx1 | tr -d ' \n')"
        case "${cpio_magic}" in
            303730373031|303730373032)
                ;;
            *)
                echo "ERROR: generated r8q initramfs ${INITRD_PATH} does not decompress to a CPIO archive (magic=${cpio_magic})" >&2
                exit 1
                ;;
        esac
    fi

    ln -sfn "boot/initrd.img-${KERNEL_VERSION}" "${TARGET_ROOT}/initrd.img"
fi

if [ "${KEEP_DEBS}" != "1" ] && [ "${DEBS_DIR}" = "${TARGET_ROOT}/srv/r8q-debs" ]; then
    rm -rf "${DEBS_DIR}"
fi
