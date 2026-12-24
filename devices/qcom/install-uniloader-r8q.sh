#!/bin/sh

set -eu

SCRIPT="$0"
DEVICE="${1:-r8q}"

UL_COMMIT="43770a04327532407194ddd3f9f35770daa01c70"
UL_ARCHIVE_URL="https://github.com/ivoszbg/uniLoader/archive/${UL_COMMIT}.tar.gz"
UL_ARCHIVE_SHA256="b4a01cc3f6b4ea39a5becdb9b37549bf75438504807676d2f0a87bf9ef0cbb93"
KCONFIG_ANCHOR_TEXT="	config SAMSUNG_R8S"
MAKEFILE_ANCHOR_TEXT='lib-$(CONFIG_SAMSUNG_R8S) += samsung/board-r8s.o'
SOC_ANCHOR_TEXT="	config SM8350"

TMPDIR="${R8Q_TMPDIR:-/var/tmp}"
mkdir -p "${TMPDIR}"
export TMPDIR
WORKDIR="$(mktemp -d "${TMPDIR}/uniloader-r8q.XXXXXX")"
cleanup() {
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT INT TERM

BUILD_ARCH="$(dpkg --print-architecture)"
if [ "${BUILD_ARCH}" = "arm64" ]; then
    CROSS_COMPILE_PREFIX=""
else
    CROSS_COMPILE_PREFIX="aarch64-linux-gnu-"
    if ! command -v "${CROSS_COMPILE_PREFIX}gcc" >/dev/null 2>&1; then
        echo "ERROR: missing cross-compiler ${CROSS_COMPILE_PREFIX}gcc for ${BUILD_ARCH} build" >&2
        exit 1
    fi
fi

KERNEL_IMAGE=""
KERNEL_VERSION=""
RAMDISK_IMAGE=""
DTB_IMAGE=""
CANDIDATE_VERSION=""
CANDIDATE_PRIORITY=""

resolve_vmlinuz_path() {
    path="/vmlinuz"
    if [ -L "${path}" ]; then
        if command -v readlink >/dev/null 2>&1; then
            resolved="$(readlink -f "${path}" 2>/dev/null || true)"
            if [ -n "${resolved}" ]; then
                printf '%s\n' "${resolved}"
                return
            fi
            target="$(readlink "${path}" 2>/dev/null || true)"
            if [ -n "${target}" ]; then
                case "${target}" in
                    /*) printf '%s\n' "${target}" ;;
                    *) printf '/%s\n' "${target}" ;;
                esac
                return
            fi
        fi
    fi
    printf '%s\n' "${path}"
}

kernel_candidate_metadata() {
    candidate="$1"
    base="$(basename "${candidate}")"
    parent="$(basename "$(dirname "${candidate}")")"

    CANDIDATE_VERSION=""
    CANDIDATE_PRIORITY=""
    case "${base}" in
        vmlinuz-*)
            CANDIDATE_VERSION="${base#vmlinuz-}"
            CANDIDATE_PRIORITY=2
            ;;
        vmlinuz|Image)
            case "${parent}" in
                linux-image-*)
                    CANDIDATE_VERSION="${parent#linux-image-}"
                    ;;
                *)
                    return 1
                    ;;
            esac
            if [ "${base}" = "Image" ]; then
                CANDIDATE_PRIORITY=0
            else
                CANDIDATE_PRIORITY=1
            fi
            ;;
        *)
            return 1
            ;;
    esac

    [ -n "${CANDIDATE_VERSION}" ] && [ -n "${CANDIDATE_PRIORITY}" ]
}

consider_candidate() {
    candidate="$1"
    kernel_candidate_metadata "${candidate}" || return 1
    version="${CANDIDATE_VERSION}"
    kernel_candidate="/boot/vmlinuz-${version}"
    packaged_kernel_candidate="/usr/lib/linux-image-${version}/vmlinuz"
    raw_kernel_candidate="/usr/lib/linux-image-${version}/Image"
    ramdisk_candidate="/boot/initrd.img-${version}"
    if [ ! -f "${ramdisk_candidate}" ]; then
        ramdisk_candidate="/boot/initramfs-${version}.img"
    fi
    dtb_candidate=""
    for dtb_path in \
        "/usr/lib/linux-image-${version}/qcom/sm8250-samsung-r8q.dtb" \
        "/usr/lib/linux-image-qcom/qcom/sm8250-samsung-r8q.dtb"
    do
        if [ -f "${dtb_path}" ]; then
            dtb_candidate="${dtb_path}"
            break
        fi
    done
    if [ -z "${dtb_candidate}" ]; then
        return 1
    fi

    if [ -f "${raw_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${raw_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        DTB_IMAGE="${dtb_candidate}"
        return 0
    fi
    if [ -f "${packaged_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${packaged_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        DTB_IMAGE="${dtb_candidate}"
        return 0
    fi
    if [ -f "${kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        DTB_IMAGE="${dtb_candidate}"
        return 0
    fi
    return 1
}

if [ -e /vmlinuz ]; then
    consider_candidate "$(resolve_vmlinuz_path)" || true
fi
if [ -z "${KERNEL_IMAGE}" ]; then
    tab="$(printf '\t')"
    for candidate in /boot/vmlinuz-* /usr/lib/linux-image-*/vmlinuz /usr/lib/linux-image-*/Image; do
        [ -f "${candidate}" ] || continue
        if kernel_candidate_metadata "${candidate}"; then
            printf '%s%s%s%s%s\n' "${CANDIDATE_VERSION}" "${tab}" "${CANDIDATE_PRIORITY}" "${tab}" "${candidate}"
        fi
    done | sort -t "${tab}" -k1,1Vr -k2,2n | cut -f3- > "${WORKDIR}/kernel-candidates.txt"
    while IFS= read -r candidate; do
        if consider_candidate "${candidate}"; then
            break
        fi
    done < "${WORKDIR}/kernel-candidates.txt"
fi

if [ -z "${KERNEL_IMAGE}" ] || [ -z "${KERNEL_VERSION}" ]; then
    echo "ERROR: unable to locate matching kernel, ramdisk, and premade DTB for r8q" >&2
    exit 1
fi
RAW_KERNEL_IMAGE="/usr/lib/linux-image-${KERNEL_VERSION}/Image"

for file in "${KERNEL_IMAGE}" "${RAMDISK_IMAGE}" "${DTB_IMAGE}"; do
    if [ ! -f "${file}" ]; then
        echo "ERROR: missing required input for r8q uniLoader build: ${file}" >&2
        exit 1
    fi
done

UL_ARCHIVE_TMP="${WORKDIR}/uniLoader-${UL_COMMIT}.tar.gz.tmp"
wget -q -O "${UL_ARCHIVE_TMP}" "${UL_ARCHIVE_URL}"
echo "${UL_ARCHIVE_SHA256}  ${UL_ARCHIVE_TMP}" | sha256sum -c -
mkdir -p "${WORKDIR}/uniLoader"
tar -xzf "${UL_ARCHIVE_TMP}" -C "${WORKDIR}/uniLoader" --strip-components=1
rm -f "${UL_ARCHIVE_TMP}"

# Register SM8250 SoC choice if not yet present in soc/Kconfig
if ! grep -Eq '^[[:space:]]*config SM8250([[:space:]]|$)' "${WORKDIR}/uniLoader/soc/Kconfig"; then
    awk -v anchor="${SOC_ANCHOR_TEXT}" '
        $0 == anchor && inserted == 0 {
            print "\tconfig SM8250"
            print "\t\tbool \"Support for QUALCOMM SM8250\""
            print "\t\tselect QUALCOMM"
            print "\t\thelp"
            print "\t\t  Say Y if your device uses Qualcomm SM8250 (Snapdragon 865)"
            print ""
            inserted=1
        }
        { print }
        END { if (inserted == 0) exit 1 }
    ' "${WORKDIR}/uniLoader/soc/Kconfig" > "${WORKDIR}/uniLoader/soc/Kconfig.tmp"
    mv "${WORKDIR}/uniLoader/soc/Kconfig.tmp" "${WORKDIR}/uniLoader/soc/Kconfig"
fi

# Add Samsung Galaxy S20 FE 5G (r8q / SM8250) board and defconfig.
# Framebuffer geometry matches premade sm8250-samsung-r8q.dtb (framebuffer@9c000000:
# 1080x2400, ARGB8888, stride=4 bytes/px). Payload and ramdisk entries sit safely
# above all SM8250 reserved-memory regions (ramoops ends at 0x9fb00000) and below
# the SM8250 DRAM hole starting at 0xb9900000.
mkdir -p "${WORKDIR}/uniLoader/board/samsung" "${WORKDIR}/uniLoader/configs"
cat > "${WORKDIR}/uniLoader/board/samsung/board-r8q.c" << 'EOF'
/* SPDX-License-Identifier: GPL-2.0 */

#include <board.h>
#include <util.h>
#include <drivers/framework.h>
#include <lib/simplefb.h>

static struct video_info r8q_fb = {
	.format = FB_FORMAT_ARGB8888,
	.width = 1080,
	.height = 2400,
	.stride = 4,
	.address = (void *)0x9c000000
};

static const struct device r8q_devices[] = {
	{ "simplefb", &r8q_fb, "fb" },
};

struct board_data board_ops = {
	.name = "samsung-r8q",
	.ops = {
	},
	.devices = r8q_devices,
	.num_devices = ARRAY_SIZE(r8q_devices),
	.quirks = 0
};
EOF

cat > "${WORKDIR}/uniLoader/configs/r8q_defconfig" << 'EOF'
CONFIG_POSITION_INDEPENDENT=y
CONFIG_LINUX_KRNL_HEADER_IMG=y
CONFIG_COMPRESS_GZIP=y
CONFIG_SM8250=y
CONFIG_SAMSUNG_R8Q=y
CONFIG_TEXT_BASE=0xa0000000
CONFIG_PAYLOAD_ENTRY=0xa0000000
CONFIG_RAMDISK_ENTRY=0xa8000000
EOF

if ! grep -Eq '^[[:space:]]*config SAMSUNG_R8Q([[:space:]]|$)' "${WORKDIR}/uniLoader/board/Kconfig"; then
    awk -v anchor="${KCONFIG_ANCHOR_TEXT}" '
        $0 == anchor && inserted == 0 {
            print "\tconfig SAMSUNG_R8Q"
            print "\t\tbool \"Samsung Galaxy S20 FE 5G (r8q)\""
            print "\t\tdepends on SM8250"
            print "\t\thelp"
            print "\t\t  Say Y if you are building uniLoader for Samsung Galaxy S20 FE 5G (SM-G781x)"
            print ""
            inserted=1
        }
        { print }
        END { if (inserted == 0) exit 1 }
    ' "${WORKDIR}/uniLoader/board/Kconfig" > "${WORKDIR}/uniLoader/board/Kconfig.tmp"
    mv "${WORKDIR}/uniLoader/board/Kconfig.tmp" "${WORKDIR}/uniLoader/board/Kconfig"
fi

if ! grep -Eq '^[[:space:]]*lib-\$\(CONFIG_SAMSUNG_R8Q\)[[:space:]]*\+=[[:space:]]*samsung/board-r8q\.o([[:space:]]|$)' "${WORKDIR}/uniLoader/board/Makefile"; then
    awk -v anchor="${MAKEFILE_ANCHOR_TEXT}" '
        $0 == anchor && inserted == 0 {
            print "lib-$(CONFIG_SAMSUNG_R8Q) += samsung/board-r8q.o"
            inserted=1
        }
        { print }
        END { if (inserted == 0) exit 1 }
    ' "${WORKDIR}/uniLoader/board/Makefile" > "${WORKDIR}/uniLoader/board/Makefile.tmp"
    mv "${WORKDIR}/uniLoader/board/Makefile.tmp" "${WORKDIR}/uniLoader/board/Makefile"
fi

mkdir -p "${WORKDIR}/uniLoader/blob"
if [ -f "${RAW_KERNEL_IMAGE}" ]; then
    cp "${RAW_KERNEL_IMAGE}" "${WORKDIR}/uniLoader/blob/Image"
else
    KERNEL_FILE_TYPE="$(file -b "${KERNEL_IMAGE}" 2>/dev/null || true)"
    case "${KERNEL_FILE_TYPE}" in
        *"gzip compressed"*)
            gunzip -c "${KERNEL_IMAGE}" > "${WORKDIR}/uniLoader/blob/Image"
            ;;
        *"XZ compressed"*)
            xzcat "${KERNEL_IMAGE}" > "${WORKDIR}/uniLoader/blob/Image"
            ;;
        *"Zstandard compressed"*)
            zstd -dc "${KERNEL_IMAGE}" > "${WORKDIR}/uniLoader/blob/Image"
            ;;
        *"Linux kernel ARM64 boot executable Image"*)
            cp "${KERNEL_IMAGE}" "${WORKDIR}/uniLoader/blob/Image"
            ;;
        *)
            echo "ERROR: unsupported r8q kernel payload format for ${KERNEL_IMAGE}: ${KERNEL_FILE_TYPE}" >&2
            exit 1
            ;;
    esac
fi
if [ ! -s "${WORKDIR}/uniLoader/blob/Image" ]; then
    echo "ERROR: generated r8q kernel payload is empty or unreadable" >&2
    exit 1
fi
cp "${DTB_IMAGE}" "${WORKDIR}/uniLoader/blob/dtb"
cp "${RAMDISK_IMAGE}" "${WORKDIR}/uniLoader/blob/ramdisk"

# Upstream uniLoader boots Linux with its embedded blob/dtb directly rather than
# ABL's runtime-patched FDT, so ensure /chosen/bootargs and /memory@80000000 are
# populated in blob/dtb.
if command -v fdtput >/dev/null 2>&1; then
    R8Q_APPEND="console=tty0 root=PARTLABEL=userdata rw rootwait rootdelay=5 clk_ignore_unused pd_ignore_unused plymouth.enable=0 irqchip.gicv3_pseudo_nmi=1 arm-smmu.disable_bypass=0 msm.r8q_zap_dyn=1 ufshcd.default_gear=1 ufshcd.clk_scaling=0 panic=30"
    R8Q_CONFIG="$(dirname "${SCRIPT}")/configs/r8q.toml"
    if [ -f "${R8Q_CONFIG}" ] && command -v tomlq >/dev/null 2>&1; then
        CFG_APPEND="$(tomlq -r 'if .device[0].append then .device[0].append else "" end' "${R8Q_CONFIG}" 2>/dev/null || true)"
        if [ -n "${CFG_APPEND}" ]; then
            R8Q_APPEND="${CFG_APPEND}"
        fi
    fi

    ROOT_UUID="$(findmnt -n -o UUID / 2>/dev/null || true)"
    if [ -z "${ROOT_UUID}" ] && [ -f /etc/fstab ]; then
        ROOT_UUID="$(awk '$1 ~ /^UUID=/ && $2 == "/" { sub(/^UUID=/, "", $1); print $1; exit }' /etc/fstab 2>/dev/null || true)"
    fi
    ROOT_PREFIX=""
    case " ${R8Q_APPEND} " in
        *" root="*)
            if [ -n "${ROOT_UUID}" ]; then
                ROOT_PREFIX="mobile.root=UUID=${ROOT_UUID} "
            elif [ -f /etc/crypttab ] && grep -Eq '^root[[:space:]]' /etc/crypttab; then
                ROOT_PREFIX="mobile.root=/dev/mapper/root "
            fi
            ;;
        *)
            if [ -n "${ROOT_UUID}" ]; then
                ROOT_PREFIX="mobile.root=UUID=${ROOT_UUID} root=UUID=${ROOT_UUID} "
            elif [ -f /etc/crypttab ] && grep -Eq '^root[[:space:]]' /etc/crypttab; then
                ROOT_PREFIX="mobile.root=/dev/mapper/root root=/dev/mapper/root "
            fi
            ;;
    esac

    ROOT_MODE=" ro"
    case " ${R8Q_APPEND} " in
        *" rw "*|*" ro "*)
            ROOT_MODE=""
            ;;
    esac

    SPLASH_ARG=" splash"
    case " ${R8Q_APPEND} " in
        *" plymouth.enable=0 "*)
            SPLASH_ARG=""
            ;;
    esac

    UNILOADER_BOOTARGS="${ROOT_PREFIX}mobile.qcomsoc=qcom/sm8250 mobile.vendor=samsung mobile.model=r8q ${R8Q_APPEND} init=/sbin/init${ROOT_MODE} loglevel=7${SPLASH_ARG}"
    echo "INFO: patching r8q uniLoader DTB /chosen/bootargs: ${UNILOADER_BOOTARGS}"
    fdtput -t s "${WORKDIR}/uniLoader/blob/dtb" /chosen bootargs "${UNILOADER_BOOTARGS}"

    # Populate SM8250 6 GiB baseline DRAM banks when the premade DTB carries a
    # zero-sized /memory@80000000 placeholder, preserving the 0xb9900000..0xc0000000
    # SM8250 memory hole so both 6 GiB and 8 GiB r8q variants boot safely.
    if command -v fdtget >/dev/null 2>&1; then
        MEM_REG="$(fdtget -t x "${WORKDIR}/uniLoader/blob/dtb" /memory@80000000 reg 2>/dev/null || true)"
        if [ "${MEM_REG}" = "0 80000000 0 0" ]; then
            echo "INFO: patching SM8250 DRAM banks into r8q uniLoader DTB /memory@80000000"
            fdtput -t x "${WORKDIR}/uniLoader/blob/dtb" /memory@80000000 reg \
                0x0 0x80000000 0x0 0x39900000 \
                0x0 0xc0000000 0x0 0xc0000000 \
                0x1 0x80000000 0x0 0x80000000
        fi
    fi
fi

JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
case "${JOBS}" in
    ''|*[!0-9]*|0)
        JOBS=1
        ;;
esac
make -C "${WORKDIR}/uniLoader" ARCH=aarch64 CROSS_COMPILE="${CROSS_COMPILE_PREFIX}" r8q_defconfig
make -C "${WORKDIR}/uniLoader" -j"${JOBS}" ARCH=aarch64 CROSS_COMPILE="${CROSS_COMPILE_PREFIX}"

# Samsung r8q boot partition is 64 MiB (0x4000000), while uncompressed uniLoader
# with the 50 MiB Image + initrd exceeds 64 MiB. Install the gzip-compressed
# uniLoader.gz (~32 MiB), which SM8250 bootimg v2 ABL decompresses natively.
UNILOADER_OUT="${WORKDIR}/uniLoader/uniLoader.gz"
if [ ! -s "${UNILOADER_OUT}" ]; then
    echo "ERROR: expected gzip-compressed uniLoader.gz was not generated" >&2
    exit 1
fi
UNILOADER_SIZE="$(wc -c < "${UNILOADER_OUT}")"
MAX_BOOTSIZE=$((0x4000000 - 0x100000))
if [ "${UNILOADER_SIZE}" -gt "${MAX_BOOTSIZE}" ]; then
    echo "ERROR: r8q uniLoader.gz (${UNILOADER_SIZE} bytes) exceeds 64 MiB boot partition headroom" >&2
    exit 1
fi
echo "INFO: built r8q uniLoader.gz (${UNILOADER_SIZE} bytes)"

install -Dm755 "${UNILOADER_OUT}" /usr/sbin/uniLoader
ln -sf /usr/sbin/uniLoader /usr/sbin/uniloader
