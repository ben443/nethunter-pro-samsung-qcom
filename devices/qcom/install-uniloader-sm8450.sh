#!/bin/sh

set -eu

SCRIPT="$0"
DEVICE="${1:-}"

UL_COMMIT="43770a04327532407194ddd3f9f35770daa01c70"
UL_ARCHIVE_URL="https://github.com/ivoszbg/uniLoader/archive/${UL_COMMIT}.tar.gz"
UL_ARCHIVE_SHA256="b4a01cc3f6b4ea39a5becdb9b37549bf75438504807676d2f0a87bf9ef0cbb93"
# Upstream uniLoader commit with native Samsung Galaxy Tab S8 Wi-Fi (gts8wifi)
# board/defconfig support and AArch64 CPACR_EL1 FPU enable in arch/aarch64/start.S.
GTS8WIFI_UL_COMMIT="ebfce2a040b120ff16d232f30978816c8c9c1317"
GTS8WIFI_UL_ARCHIVE_URL="https://github.com/ivoszbg/uniLoader/archive/${GTS8WIFI_UL_COMMIT}.tar.gz"
GTS8WIFI_UL_ARCHIVE_SHA256="4505253f2c78f14ad80066a3aa03d8d5b4f34df3166c9ccef5668dbd29b10ce0"
PORT_REPO_REF="c663da1b06c8e660a1dee107cfa26511080a8819"
PORT_BASE_URL="https://raw.githubusercontent.com/aaronsb/sm-x800-linux/${PORT_REPO_REF}/pmaports-overlay/uniloader-port"
BOARD_FILE="board/samsung/board-gts8pwifi.c"
BOARD_SHA256="f8a94f908f8a46a4e7cb6a39811d462afe06289993359fd7542a290de14c6de7"
DEFCONFIG_FILE="configs/gts8pwifi_defconfig"
DEFCONFIG_SHA256="23c622f0a93017c82de673fcfc2c01315f06ab74317a8bd56cfd04dc47fcdc66"
REGISTRATION_FILE="REGISTRATION.txt"
REGISTRATION_SHA256="52656f6b21b38488afcae99b1ca818b57eac4d1f974dc61c35287d659eddc0cd"
KCONFIG_ANCHOR_TEXT="	config SAMSUNG_R8S"
MAKEFILE_ANCHOR_TEXT='lib-$(CONFIG_SAMSUNG_R8S) += samsung/board-r8s.o'

TMPDIR="${SM8450_TMPDIR:-/var/tmp}"
mkdir -p "${TMPDIR}"
export TMPDIR
WORKDIR="$(mktemp -d "${TMPDIR}/uniloader-sm8450.XXXXXX")"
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
        echo "ERROR: missing cross-compiler ${CROSS_COMPILE_PREFIX}gcc for ${BUILD_ARCH} build"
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
    if command -v readlink >/dev/null 2>&1; then
        resolved="$(readlink -f "${path}" 2>/dev/null || true)"
        if [ -n "${resolved}" ]; then
            printf '%s\n' "${resolved}"
            return
        fi
        if [ -L "${path}" ]; then
            link_target="$(readlink "${path}" 2>/dev/null || true)"
            if [ -n "${link_target}" ]; then
                case "${link_target}" in
                    /*) printf '%s\n' "${link_target}" ;;
                    *) printf '%s\n' "$(dirname "${path}")/${link_target}" ;;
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
    for dtb_name in \
        "sm8450-galaxy-tab-s8-5g.dtb" \
        "sm8450-samsung-gts8wifi.dtb" \
        "sm8450-samsung-gts8pwifi.dtb"
    do
        dtb_path="/usr/lib/linux-image-${version}/qcom/${dtb_name}"
        if [ -f "${dtb_path}" ]; then
            dtb_candidate="${dtb_path}"
            break
        fi
    done
    if [ -z "${dtb_candidate}" ]; then
        return 1
    fi

    if [ -f "${raw_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ] && [ -f "${dtb_candidate}" ]; then
        KERNEL_IMAGE="${raw_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        DTB_IMAGE="${dtb_candidate}"
        return 0
    fi
    if [ -f "${packaged_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ] && [ -f "${dtb_candidate}" ]; then
        KERNEL_IMAGE="${packaged_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        DTB_IMAGE="${dtb_candidate}"
        return 0
    fi
    if [ -f "${kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ] && [ -f "${dtb_candidate}" ]; then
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
    echo "WARN: unable to locate matching kernel, ramdisk, and DTB artifacts for sm8450; skipping uniLoader build"
    exit 0
fi
RAW_KERNEL_IMAGE="/usr/lib/linux-image-${KERNEL_VERSION}/Image"
if [ -e "${RAW_KERNEL_IMAGE}" ] && [ ! -f "${RAW_KERNEL_IMAGE}" ]; then
    echo "ERROR: raw kernel image path is not a regular file: ${RAW_KERNEL_IMAGE}"
    exit 1
fi
if [ -e "${RAW_KERNEL_IMAGE}" ] && { [ ! -r "${RAW_KERNEL_IMAGE}" ] || [ ! -s "${RAW_KERNEL_IMAGE}" ]; }; then
    echo "ERROR: raw kernel image exists but is unreadable or empty: ${RAW_KERNEL_IMAGE}"
    exit 1
fi

IS_GTS8WIFI=0
if [ "${DEVICE}" = "gts8wifi" ] || [ "$(basename "${DTB_IMAGE}")" = "sm8450-samsung-gts8wifi.dtb" ]; then
    IS_GTS8WIFI=1
fi

for file in "${KERNEL_IMAGE}" "${DTB_IMAGE}"; do
    if [ ! -f "${file}" ]; then
        echo "ERROR: missing required input for uniLoader build: ${file}"
        exit 1
    fi
done
if [ "${IS_GTS8WIFI}" -ne 1 ] && [ ! -f "${RAMDISK_IMAGE}" ]; then
    echo "ERROR: missing required ramdisk input for uniLoader build: ${RAMDISK_IMAGE}"
    exit 1
fi

if [ "${IS_GTS8WIFI}" -eq 1 ]; then
    UL_ARCHIVE_TMP="${WORKDIR}/uniLoader-${GTS8WIFI_UL_COMMIT}.tar.gz.tmp"
    wget -q -O "${UL_ARCHIVE_TMP}" "${GTS8WIFI_UL_ARCHIVE_URL}"
    echo "${GTS8WIFI_UL_ARCHIVE_SHA256}  ${UL_ARCHIVE_TMP}" | sha256sum -c -
    mkdir -p "${WORKDIR}/uniLoader"
    tar -xzf "${UL_ARCHIVE_TMP}" -C "${WORKDIR}/uniLoader" --strip-components=1
    TARGET_DEFCONFIG="gts8wifi_defconfig"
else
    UL_ARCHIVE_TMP="${WORKDIR}/uniLoader-${UL_COMMIT}.tar.gz.tmp"
    wget -q -O "${UL_ARCHIVE_TMP}" "${UL_ARCHIVE_URL}"
    echo "${UL_ARCHIVE_SHA256}  ${UL_ARCHIVE_TMP}" | sha256sum -c -
    mkdir -p "${WORKDIR}/uniLoader"
    tar -xzf "${UL_ARCHIVE_TMP}" -C "${WORKDIR}/uniLoader" --strip-components=1
    TARGET_DEFCONFIG="gts8pwifi_defconfig"

    mkdir -p "${WORKDIR}/uniLoader/board/samsung" "${WORKDIR}/uniLoader/configs"
    BOARD_TMP="${WORKDIR}/board-gts8pwifi.c.tmp"
    DEFCONFIG_TMP="${WORKDIR}/gts8pwifi_defconfig.tmp"
    REGISTRATION_TMP="${WORKDIR}/${REGISTRATION_FILE}.tmp"
    wget -q -O "${BOARD_TMP}" "${PORT_BASE_URL}/${BOARD_FILE}"
    wget -q -O "${DEFCONFIG_TMP}" "${PORT_BASE_URL}/${DEFCONFIG_FILE}"
    wget -q -O "${REGISTRATION_TMP}" "${PORT_BASE_URL}/${REGISTRATION_FILE}"

    echo "${BOARD_SHA256}  ${BOARD_TMP}" | sha256sum -c -
    echo "${DEFCONFIG_SHA256}  ${DEFCONFIG_TMP}" | sha256sum -c -
    echo "${REGISTRATION_SHA256}  ${REGISTRATION_TMP}" | sha256sum -c -
    mv "${BOARD_TMP}" "${WORKDIR}/uniLoader/${BOARD_FILE}"
    mv "${DEFCONFIG_TMP}" "${WORKDIR}/uniLoader/${DEFCONFIG_FILE}"
    mv "${REGISTRATION_TMP}" "${WORKDIR}/${REGISTRATION_FILE}"

    PARSED_LINE=""
    PARSED_TEXT=""
    parse_registration_entry() {
        target_file="$1"
        prefix="reference/uniLoader/${target_file}:"
        entry="$(awk -v prefix="${prefix}" 'index($0, prefix) == 1 { print }' "${WORKDIR}/${REGISTRATION_FILE}")"
        count="$(printf '%s\n' "${entry}" | sed '/^$/d' | awk 'END { print NR }')"
        if [ "${count}" -ne 1 ]; then
            echo "ERROR: expected exactly one registration entry for ${target_file}"
            exit 1
        fi
        line_and_text="${entry#${prefix}}"
        PARSED_LINE="${line_and_text%%:*}"
        PARSED_TEXT="${line_and_text#${PARSED_LINE}:}"
        case "${PARSED_LINE}" in
            ''|*[!0-9]*)
                echo "ERROR: invalid registration line number for ${target_file}: ${PARSED_LINE}"
                exit 1
                ;;
        esac
    }

    parse_registration_entry "board/Makefile"
    MAKEFILE_REG_LINE="${PARSED_LINE}"
    MAKEFILE_REG_TEXT="${PARSED_TEXT}"
    parse_registration_entry "board/Kconfig"
    KCONFIG_REG_LINE="${PARSED_LINE}"
    KCONFIG_REG_TEXT="${PARSED_TEXT}"
    for required in "${MAKEFILE_REG_LINE}" "${MAKEFILE_REG_TEXT}" "${KCONFIG_REG_LINE}" "${KCONFIG_REG_TEXT}"; do
        if [ -z "${required}" ]; then
            echo "ERROR: invalid registration metadata for gts8pwifi board integration"
            exit 1
        fi
    done

    if ! grep -Eq '^[[:space:]]*config[[:space:]]+SAMSUNG_GTS8PWIFI$' "${WORKDIR}/uniLoader/board/Kconfig"; then
        if awk -v line="${KCONFIG_REG_LINE}" -v reg_text="${KCONFIG_REG_TEXT}" -v anchor_text="${KCONFIG_ANCHOR_TEXT}" '
            BEGIN { inserted=0; drift=0 }
            NR==line && inserted==0 {
                if ($0 != anchor_text) {
                    drift=1
                    exit 2
                }
                gsub(/^[ \t]+/, "", reg_text)
                print "\t" reg_text
                print "\t\tbool \"Support for Samsung Galaxy Tab S8 WiFi\""
                print "\t\tdefault n"
                print "\t\tdepends on SM8450"
                print "\t\thelp"
                print "\t\t  Say Y if you want to include support for Samsung Galaxy Tab S8 WiFi"
                print ""
                print
                inserted=1
                next
            }
            { print }
            END { if (inserted==0 && drift==0) exit 1 }
        ' "${WORKDIR}/uniLoader/board/Kconfig" > "${WORKDIR}/uniLoader/board/Kconfig.tmp"; then
            :
        else
            awk_rc=$?
            if [ "${awk_rc}" -eq 2 ]; then
                echo "ERROR: board/Kconfig anchor content drift detected at line ${KCONFIG_REG_LINE}"
            else
                echo "ERROR: failed to locate board/Kconfig insertion point at line ${KCONFIG_REG_LINE}"
            fi
            exit 1
        fi
        mv "${WORKDIR}/uniLoader/board/Kconfig.tmp" "${WORKDIR}/uniLoader/board/Kconfig"
    fi

    if ! grep -Eq '^lib-\$\(CONFIG_SAMSUNG_GTS8PWIFI\)[[:space:]]+\+=[[:space:]]+samsung/board-gts8pwifi\.o$' "${WORKDIR}/uniLoader/board/Makefile"; then
        if awk -v line="${MAKEFILE_REG_LINE}" -v reg_text="${MAKEFILE_REG_TEXT}" -v anchor_text="${MAKEFILE_ANCHOR_TEXT}" '
            BEGIN { inserted=0; drift=0 }
            NR==line && inserted==0 {
                if ($0 != anchor_text) {
                    drift=1
                    exit 2
                }
                print reg_text
                print
                inserted=1
                next
            }
            { print }
            END { if (inserted==0 && drift==0) exit 1 }
        ' "${WORKDIR}/uniLoader/board/Makefile" > "${WORKDIR}/uniLoader/board/Makefile.tmp"; then
            :
        else
            awk_rc=$?
            if [ "${awk_rc}" -eq 2 ]; then
                echo "ERROR: board/Makefile anchor content drift detected at line ${MAKEFILE_REG_LINE}"
            else
                echo "ERROR: failed to locate board/Makefile insertion point at line ${MAKEFILE_REG_LINE}"
            fi
            exit 1
        fi
        mv "${WORKDIR}/uniLoader/board/Makefile.tmp" "${WORKDIR}/uniLoader/board/Makefile"
    fi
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
        *"PE32+"*"executable"*)
            OBJCOPY_BIN="${CROSS_COMPILE_PREFIX}objcopy"
            if ! command -v "${OBJCOPY_BIN}" >/dev/null 2>&1; then
                echo "ERROR: missing ${OBJCOPY_BIN} to extract EFI-wrapped kernel payload"
                exit 1
            fi
            "${OBJCOPY_BIN}" --dump-section .linux="${WORKDIR}/uniLoader/blob/Image" "${KERNEL_IMAGE}"
            if [ ! -s "${WORKDIR}/uniLoader/blob/Image" ]; then
                echo "ERROR: failed to extract EFI-wrapped kernel payload from ${KERNEL_IMAGE}"
                exit 1
            fi
            ;;
        *"Linux kernel ARM64 boot executable Image"*)
            cp "${KERNEL_IMAGE}" "${WORKDIR}/uniLoader/blob/Image"
            ;;
        *)
            echo "ERROR: unsupported kernel payload format for ${KERNEL_IMAGE}: ${KERNEL_FILE_TYPE}"
            exit 1
            ;;
    esac
fi
if [ ! -s "${WORKDIR}/uniLoader/blob/Image" ]; then
    echo "ERROR: generated kernel payload is empty or unreadable"
    exit 1
fi
cp "${DTB_IMAGE}" "${WORKDIR}/uniLoader/blob/dtb"
if [ "${IS_GTS8WIFI}" -ne 1 ]; then
    cp "${RAMDISK_IMAGE}" "${WORKDIR}/uniLoader/blob/ramdisk"
fi

# Samsung Galaxy Tab S8 Wi-Fi (gts8wifi / SM-X700):
# Match ben443/uniLoader-gts8wifi (native board-gts8wifi.c + CPACR_EL1 FPU fix,
# CONFIG_TEXT_BASE=0x81400000, CONFIG_PAYLOAD_ENTRY=0x80b900000, no embedded
# ramdisk so uniLoader stays cleanly inside the 42 MiB 0x81400000..0x83e00000
# unreserved DRAM window) and bake the NetHunter Pro cmdline into blob/dtb
# /chosen/bootargs because uniLoader boots Linux directly with its embedded DTB.
if [ "${IS_GTS8WIFI}" -eq 1 ]; then
    # Verify embedded kernel Image and rootfs /lib/modules/<ver> match exactly
    if ! grep -aFq "Linux version ${KERNEL_VERSION} " "${WORKDIR}/uniLoader/blob/Image"; then
        echo "ERROR: uniLoader blob/Image does not match KERNEL_VERSION '${KERNEL_VERSION}'" >&2
        exit 1
    fi
    if [ ! -d "/lib/modules/${KERNEL_VERSION}" ] && [ ! -d "/usr/lib/modules/${KERNEL_VERSION}" ]; then
        echo "ERROR: rootfs modules directory missing for uniLoader kernel '${KERNEL_VERSION}'" >&2
        exit 1
    fi

    # Configure no-ramdisk gts8wifi_defconfig matching ben443/uniLoader-gts8wifi
    GTS8_DEFCONFIG="${WORKDIR}/uniLoader/configs/${TARGET_DEFCONFIG}"
    sed -i \
        -e '/^CONFIG_RAMDISK_PATH=/d' \
        -e '/^CONFIG_RAMDISK_NO_COPY=/d' \
        -e '/^CONFIG_LIBFDT=/d' \
        -e '/^# CONFIG_LIBFDT is not set$/d' \
        "${GTS8_DEFCONFIG}"
    cat >> "${GTS8_DEFCONFIG}" <<'EOF'
CONFIG_RAMDISK_PATH="/dev/null"
CONFIG_RAMDISK_NO_COPY=y
# CONFIG_LIBFDT is not set
EOF

    if command -v fdtput >/dev/null 2>&1; then
        GTS8_APPEND="console=tty0 quiet vt.global_cursor_default=0 root=/dev/sda38 rootwait clk_ignore_unused pd_ignore_unused arm-smmu.disable_bypass=0 usbcore.autosuspend=-1 panic=10 modprobe.blacklist=qcrypto,qcom_rng,qcom_stats,fastrpc,snd_soc_lpass_wsa_macro,qcom_battmgr"
        GTS8_CONFIG="$(dirname "${SCRIPT}")/configs/gts8wifi.toml"
        if [ -f "${GTS8_CONFIG}" ] && command -v tomlq >/dev/null 2>&1; then
            CFG_APPEND="$(tomlq -r 'if .device[0].append then .device[0].append else "" end' "${GTS8_CONFIG}" 2>/dev/null || true)"
            if [ -n "${CFG_APPEND}" ]; then
                GTS8_APPEND="${CFG_APPEND}"
            fi
        fi

        ROOT_PREFIX=""
        case " ${GTS8_APPEND} " in
            *" root="*)
                # Explicit root= device (e.g. root=/dev/sda38) requested:
                # do not inject any UUID= root parameter into /chosen/bootargs.
                ROOT_PREFIX=""
                ;;
            *)
                ROOT_UUID="$(findmnt -n -o UUID / 2>/dev/null || true)"
                if [ -z "${ROOT_UUID}" ] && [ -f /etc/fstab ]; then
                    ROOT_UUID="$(awk '$1 ~ /^UUID=/ && $2 == "/" { sub(/^UUID=/, "", $1); print $1; exit }' /etc/fstab 2>/dev/null || true)"
                fi
                if [ -n "${ROOT_UUID}" ]; then
                    ROOT_PREFIX="mobile.root=UUID=${ROOT_UUID} root=UUID=${ROOT_UUID} "
                elif [ -f /etc/crypttab ] && grep -Eq '^root[[:space:]]' /etc/crypttab; then
                    ROOT_PREFIX="mobile.root=/dev/mapper/root root=/dev/mapper/root "
                fi
                ;;
        esac

        ROOT_MODE=" ro"
        case " ${GTS8_APPEND} " in
            *" rw "*|*" ro "*)
                ROOT_MODE=""
                ;;
        esac

        LOGLEVEL_ARG=" loglevel=7"
        case " ${GTS8_APPEND} " in
            *" quiet "*|*" loglevel="*)
                LOGLEVEL_ARG=""
                ;;
        esac

        SPLASH_ARG=" splash"
        case " ${GTS8_APPEND} " in
            *" plymouth.enable=0 "*|*" splash "*)
                SPLASH_ARG=""
                ;;
        esac

        UNILOADER_BOOTARGS="${ROOT_PREFIX}mobile.qcomsoc=qcom/sm8450 mobile.vendor=samsung mobile.model=gts8wifi ${GTS8_APPEND} init=/sbin/init${ROOT_MODE}${LOGLEVEL_ARG}${SPLASH_ARG}"
        echo "INFO: patching uniLoader DTB /chosen/bootargs: ${UNILOADER_BOOTARGS}"
        fdtput -t s "${WORKDIR}/uniLoader/blob/dtb" /chosen bootargs "${UNILOADER_BOOTARGS}"
    fi
fi

JOBS="$(getconf _NPROCESSORS_ONLN 2>/dev/null || echo 1)"
case "${JOBS}" in
    ''|*[!0-9]*|0)
        JOBS=1
        ;;
esac
make -C "${WORKDIR}/uniLoader" ARCH=aarch64 CROSS_COMPILE="${CROSS_COMPILE_PREFIX}" "${TARGET_DEFCONFIG}"
if [ "${IS_GTS8WIFI}" -eq 1 ]; then
    grep -qx 'CONFIG_TEXT_BASE=0x81400000' "${WORKDIR}/uniLoader/.config"
    grep -qx 'CONFIG_PAYLOAD_ENTRY=0x80b900000' "${WORKDIR}/uniLoader/.config"
    grep -qx 'CONFIG_RAMDISK_NO_COPY=y' "${WORKDIR}/uniLoader/.config"
    grep -qx 'CONFIG_RAMDISK_PATH="/dev/null"' "${WORKDIR}/uniLoader/.config"
    grep -qx '# CONFIG_LIBFDT is not set' "${WORKDIR}/uniLoader/.config"
fi
make -C "${WORKDIR}/uniLoader" -j"${JOBS}" ARCH=aarch64 CROSS_COMPILE="${CROSS_COMPILE_PREFIX}"

if [ "${IS_GTS8WIFI}" -eq 1 ]; then
    # CONFIG_TEXT_BASE (0x81400000) to next reserved-memory (0x83e00000) is 42 MiB.
    UNILOADER_SIZE="$(wc -c < "${WORKDIR}/uniLoader/uniLoader" | tr -d '[:space:]')"
    MAX_GTS8_UNILOADER_SIZE=44040192
    if [ "${UNILOADER_SIZE}" -ge "${MAX_GTS8_UNILOADER_SIZE}" ]; then
        echo "ERROR: gts8wifi uniLoader (${UNILOADER_SIZE} bytes) exceeds 42 MiB window before 0x83e00000" >&2
        exit 1
    fi
    echo "INFO: built gts8wifi uniLoader (${UNILOADER_SIZE} bytes, no ramdisk, TEXT_BASE=0x81400000)"
fi

install -Dm755 "${WORKDIR}/uniLoader/uniLoader" /usr/sbin/uniLoader
ln -sf /usr/sbin/uniLoader /usr/sbin/uniloader
