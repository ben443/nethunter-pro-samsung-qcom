#!/bin/sh

set -eu

RESUME_CONF="/etc/initramfs-tools/conf.d/resume"
BACKUP=""
HAD_RESUME=0
UPDATED=0

cleanup() {
    if [ "${HAD_RESUME}" -eq 1 ]; then
        mv "${BACKUP}" "${RESUME_CONF}"
    else
        rm -f "${RESUME_CONF}" "${BACKUP}"
    fi
}
trap cleanup EXIT

mkdir -p "$(dirname "${RESUME_CONF}")"

if [ -f "${RESUME_CONF}" ]; then
    BACKUP="$(mktemp)"
    cp "${RESUME_CONF}" "${BACKUP}"
    HAD_RESUME=1
fi

echo "RESUME=none" > "${RESUME_CONF}"

REQUIRED_MODULES="ufs-qcom qcom_ice phy-qcom-qmp-ufs phy-qcom-snps-femto-v2"

for kernel_image in /boot/vmlinuz-*; do
    [ -f "${kernel_image}" ] || continue
    version="${kernel_image#/boot/vmlinuz-}"
    case "${version}" in
        *.gz|*.xz|*.zst|*.lz4|*.bz2)
            version="${version%.*}"
            ;;
    esac
    [ -d "/lib/modules/${version}" ] || [ -d "/usr/lib/linux-image-${version}" ] || continue

    MODULAR_REQUIRED=""
    for module in ${REQUIRED_MODULES}; do
        mod_file="$(modinfo -F filename -k "${version}" "${module}" 2>/dev/null || true)"
        if [ -z "${mod_file}" ]; then
            echo "ERROR: required r8q driver ${module} is neither built-in nor a module for ${version}" >&2
            exit 1
        fi
        case "${mod_file}" in
            "(builtin)"|builtin)
                echo "INFO: r8q driver ${module} is built-in for ${version}"
                ;;
            *)
                MODULAR_REQUIRED="${MODULAR_REQUIRED} ${module}"
                ;;
        esac
    done

    initrd="/boot/initrd.img-${version}"
    if [ -f "${initrd}" ]; then
        update-initramfs -u -k "${version}"
    else
        update-initramfs -c -k "${version}"
    fi
    if [ ! -s "${initrd}" ] || ! command -v lsinitramfs >/dev/null 2>&1; then
        echo "ERROR: unable to inspect generated r8q initramfs ${initrd}" >&2
        exit 1
    fi
    initrd_contents="$(lsinitramfs "${initrd}")"
    for module in ${MODULAR_REQUIRED}; do
        if ! printf '%s\n' "${initrd_contents}" | grep -Eq "/${module}[.]ko([.][[:alnum:]]+)?$"; then
            echo "ERROR: generated r8q initramfs is missing required module ${module}" >&2
            exit 1
        fi
    done
    if ! gzip -t "${initrd}" >/dev/null 2>&1; then
        echo "ERROR: generated r8q initramfs ${initrd} is not gzip-compressed (check COMPRESS=gzip)" >&2
        exit 1
    fi
    cpio_magic="$(gzip -dc "${initrd}" 2>/dev/null | dd bs=1 count=6 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    case "${cpio_magic}" in
        303730373031|303730373032)
            ;;
        *)
            echo "ERROR: generated r8q initramfs ${initrd} does not decompress to a CPIO archive (magic=${cpio_magic})" >&2
            exit 1
            ;;
    esac
    UPDATED=1
done

if [ "${UPDATED}" -eq 0 ]; then
    echo "ERROR: no installed r8q kernel artifacts found for initramfs update" >&2
    exit 1
fi
