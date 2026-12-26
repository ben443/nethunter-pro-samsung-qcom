#!/bin/sh

SCRIPT="$0"
DEVICE="$1"
TMPDIR="${QCOM_TMPDIR:-/var/tmp}"
mkdir -p "${TMPDIR}"
export TMPDIR
WORKDIR="$(mktemp -d "${TMPDIR}/qcom-bootloader.XXXXXX")"

cleanup() {
    rm -rf "${WORKDIR}"
}
trap cleanup EXIT INT TERM

CONFIG="$(dirname ${SCRIPT})/configs/${DEVICE}.toml"
if ! [ -f "${CONFIG}" ]; then
    echo "ERROR: No configuration for device type '${DEVICE}'!"
    exit 1
fi

bootimg_offsets() {
    local BOOTIMG="$1"

    local VERSION="$(echo "${BOOTIMG}" | jq -r 'if .version then .version else 0 end' -)"
    local KERNEL="$(echo "${BOOTIMG}" | jq -r '.kernel + .base' -)"
    local RAMDISK="$(echo "${BOOTIMG}" | jq -r '.ramdisk + .base' -)"
    local SECOND="$(echo "${BOOTIMG}" | jq -r '.second + .base' -)"
    local TAGS="$(echo "${BOOTIMG}" | jq -r '.tags + .base' -)"
    local PAGE_SIZE="$(echo "${BOOTIMG}" | jq -r '.pagesize' -)"
    local DTB="$(echo "${BOOTIMG}" | jq -r 'if .dtb then .dtb + .base else "" end' -)"
    local BOARD OS_VERSION OS_PATCH_LEVEL
    BOARD="$(echo "${BOOTIMG}" | jq -r 'if .board then .board else "" end' -)"
    OS_VERSION="$(echo "${BOOTIMG}" | jq -r 'if .os_version then .os_version else "" end' -)"
    OS_PATCH_LEVEL="$(echo "${BOOTIMG}" | jq -r 'if .os_patch_level then .os_patch_level else "" end' -)"

    if [ "${VERSION}" -ge 3 ]; then
        # Android boot image header v3/v4 uses fixed 4096-byte pages and omits
        # legacy load-address, second, tags, board, and boot-partition DTB fields.
        local ARGS="--header_version ${VERSION}"
        if [ "${OS_VERSION}" ]; then
            ARGS="${ARGS} --os_version ${OS_VERSION}"
        fi
        if [ "${OS_PATCH_LEVEL}" ]; then
            ARGS="${ARGS} --os_patch_level ${OS_PATCH_LEVEL}"
        fi
        echo "${ARGS}"
        return 0
    fi

    # Offsets above already include the configured base.
    local ARGS="--base 0 --kernel_offset ${KERNEL} --ramdisk_offset ${RAMDISK}"
    ARGS="${ARGS} --second_offset ${SECOND} --tags_offset ${TAGS}"
    ARGS="${ARGS} --pagesize ${PAGE_SIZE}"

    if [ "${VERSION}" != "0" ]; then
        ARGS="${ARGS} --header_version ${VERSION}"
    fi

    if [ "${DTB}" ]; then
        ARGS="${ARGS} --dtb_offset ${DTB}"
    fi

    if [ "${BOARD}" ]; then
        ARGS="${ARGS} --board ${BOARD}"
    fi
    if [ "${OS_VERSION}" ]; then
        ARGS="${ARGS} --os_version ${OS_VERSION}"
    fi
    if [ "${OS_PATCH_LEVEL}" ]; then
        ARGS="${ARGS} --os_patch_level ${OS_PATCH_LEVEL}"
    fi

    echo "${ARGS}"
}

ROOTPART="UUID=$(findmnt -n -o UUID /)"
if [ "${ROOTPART}" = "UUID=" ]; then
    # This means we're using an encrypted rootfs
    ROOTPART="/dev/mapper/root"
fi
KERNEL_IMAGE=""
KERNEL_VERSION=""
RAMDISK_IMAGE=""
CANDIDATE_VERSION=""
CANDIDATE_PRIORITY=""

resolve_ramdisk_path() {
    version="$1"
    for candidate in "/boot/initrd.img-${version}" "/boot/initramfs-${version}.img"; do
        if [ -f "${candidate}" ] && [ ! -L "${candidate}" ]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done
    return 1
}

ensure_gzip_artifact() {
    input="$1"
    output="$2"

    if gzip -t "${input}" >/dev/null 2>&1; then
        cp "${input}" "${output}"
    else
        gzip -n -c "${input}" > "${output}"
    fi
}

is_cpio_magic() {
    case "$1" in
        303730373031|303730373032) return 0 ;;
        *) return 1 ;;
    esac
}

ensure_gzip_ramdisk() {
    input="$1"
    output="$2"
    magic="$(dd if="${input}" bs=1 count=6 2>/dev/null | od -An -tx1 | tr -d ' \n')"

    case "${magic}" in
        1f8b*)
            if ! gzip -t "${input}" >/dev/null 2>&1; then
                echo "ERROR: ramdisk ${input} has gzip magic but failed integrity check" >&2
                return 1
            fi
            cp "${input}" "${output}"
            ;;
        28b52ffd*)
            if ! command -v zstd >/dev/null 2>&1; then
                echo "ERROR: ramdisk ${input} is zstd-compressed but zstd is not installed" >&2
                return 1
            fi
            zstd -dc "${input}" | gzip -n -c > "${output}" || return 1
            ;;
        fd377a585a00)
            if ! command -v xz >/dev/null 2>&1; then
                echo "ERROR: ramdisk ${input} is xz-compressed but xz is not installed" >&2
                return 1
            fi
            xz -dc "${input}" | gzip -n -c > "${output}" || return 1
            ;;
        02214c18*|04224d18*)
            if ! command -v lz4 >/dev/null 2>&1; then
                echo "ERROR: ramdisk ${input} is lz4-compressed but lz4 is not installed" >&2
                return 1
            fi
            lz4 -dc "${input}" | gzip -n -c > "${output}" || return 1
            ;;
        425a68*)
            if ! command -v bzip2 >/dev/null 2>&1; then
                echo "ERROR: ramdisk ${input} is bzip2-compressed but bzip2 is not installed" >&2
                return 1
            fi
            bzip2 -dc "${input}" | gzip -n -c > "${output}" || return 1
            ;;
        303730373031|303730373032)
            gzip -n -c "${input}" > "${output}" || return 1
            ;;
        *)
            echo "ERROR: unrecognized ramdisk format for ${input} (magic=${magic})" >&2
            return 1
            ;;
    esac

    if ! gzip -t "${output}" >/dev/null 2>&1; then
        echo "ERROR: output ramdisk ${output} failed gzip verification" >&2
        return 1
    fi
    inner_magic="$(gzip -dc "${output}" 2>/dev/null | dd bs=1 count=6 2>/dev/null | od -An -tx1 | tr -d ' \n')"
    if ! is_cpio_magic "${inner_magic}"; then
        echo "ERROR: gzip ramdisk ${output} does not decompress to a CPIO archive (magic=${inner_magic})" >&2
        return 1
    fi
    return 0
}

ensure_ramdisk_for_version() {
    version="$1"
    if resolve_ramdisk_path "${version}" >/dev/null 2>&1; then
        return 0
    fi

    if ! command -v update-initramfs >/dev/null 2>&1; then
        return 1
    fi

    regen_status=0
    (
        resume_conf="/etc/initramfs-tools/conf.d/resume"
        resume_dir="$(dirname "${resume_conf}")"
        backup=""
        had_resume=0
        cleanup_resume_override() {
            if [ "${had_resume}" -eq 1 ]; then
                if [ -e "${resume_conf}" ] && [ ! -f "${resume_conf}" ] && [ ! -L "${resume_conf}" ]; then
                    rm -f "${backup}"
                    return 1
                fi
                rm -f "${resume_conf}" || return 1
                mv "${backup}" "${resume_conf}" || return 1
            else
                rm -f "${resume_conf}" "${backup}"
            fi
        }
        trap cleanup_resume_override EXIT

        if [ -L "${resume_dir}" ]; then
            exit 1
        fi
        if [ -e "${resume_dir}" ] && [ ! -d "${resume_dir}" ]; then
            exit 1
        fi
        mkdir -p "${resume_dir}" || exit 1
        if [ -L "${resume_conf}" ]; then
            exit 1
        fi
        if [ -e "${resume_conf}" ] && [ ! -f "${resume_conf}" ]; then
            exit 1
        fi
        if [ -f "${resume_conf}" ]; then
            backup="${resume_conf}.copilot-bak.$$"
            mv "${resume_conf}" "${backup}" || exit 1
            had_resume=1
        fi
        echo "RESUME=none" > "${resume_conf}" || exit 1
        update-initramfs -c -k "${version}" || exit 1
    ) || regen_status=$?

    if [ "${regen_status}" -ne 0 ]; then
        return 1
    fi

    if resolve_ramdisk_path "${version}" >/dev/null 2>&1; then
        return 0
    fi
    return 1
}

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

consider_kernel_candidate() {
    candidate="$1"
    kernel_candidate_metadata "${candidate}" || return 1
    version="${CANDIDATE_VERSION}"
    kernel_candidate="/boot/vmlinuz-${version}"
    packaged_kernel_candidate="/usr/lib/linux-image-${version}/vmlinuz"
    raw_kernel_candidate="/usr/lib/linux-image-${version}/Image"
    ramdisk_candidate="$(resolve_ramdisk_path "${version}" || true)"
    if [ ! -f "${ramdisk_candidate}" ]; then
        ensure_ramdisk_for_version "${version}" || true
        ramdisk_candidate="$(resolve_ramdisk_path "${version}" || true)"
    fi

    if [ -f "${raw_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${raw_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        return 0
    fi
    if [ -f "${packaged_kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${packaged_kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        return 0
    fi
    if [ -f "${kernel_candidate}" ] && [ -f "${ramdisk_candidate}" ]; then
        KERNEL_IMAGE="${kernel_candidate}"
        KERNEL_VERSION="${version}"
        RAMDISK_IMAGE="${ramdisk_candidate}"
        return 0
    fi
    return 1
}

resolve_dtb_path() {
    local dtb_name="$1"
    local REPO_ROOT="$(dirname "${SCRIPT}")"

    # The r8q kernel package may carry an older DTB than the repository's
    # firmware-framebuffer fix. Prefer the refreshed overlay when present.
    if [ "${DEVICE}" = "r8q" ]; then
        candidate="/usr/lib/linux-image-qcom/qcom/${dtb_name}"
        if [ -f "${candidate}" ]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    fi
    
    for candidate in \
        "${REPO_ROOT}/${dtb_name}" \
        "${REPO_ROOT}/qcom/${dtb_name}" \
        "${REPO_ROOT}/blob/${DEVICE}/${dtb_name}" \
        "/usr/lib/linux-image-${KERNEL_VERSION}/qcom/${dtb_name}" \
        "/usr/lib/linux-image-qcom/qcom/${dtb_name}"
    do
        if [ -f "${candidate}" ]; then
            printf '%s\n' "${candidate}"
            return 0
        fi
    done

    return 1
}

if [ -e /vmlinuz ]; then
    consider_kernel_candidate "$(resolve_vmlinuz_path)" || true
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
        if consider_kernel_candidate "${candidate}"; then
            break
        fi
    done < "${WORKDIR}/kernel-candidates.txt"
fi
if [ -z "${KERNEL_IMAGE}" ] || [ -z "${KERNEL_VERSION}" ] || [ -z "${RAMDISK_IMAGE}" ]; then
    if [ "${DEVICE}" = "r8q" ] || [ "${DEVICE}" = "gts8wifi" ]; then
        echo "ERROR: unable to locate matching kernel and ramdisk artifacts for ${DEVICE}" >&2
        exit 1
    fi
    echo "WARN: unable to locate matching kernel and ramdisk artifacts for ${DEVICE}; skipping boot image generation"
    exit 0
fi

if [ "${DEVICE}" = "r8q" ]; then
    GZIP_KERNEL="${WORKDIR}/kernel-${KERNEL_VERSION}.gz"
    GZIP_RAMDISK="${WORKDIR}/ramdisk-${KERNEL_VERSION}.gz"
    if ! ensure_gzip_artifact "${KERNEL_IMAGE}" "${GZIP_KERNEL}" ||
        ! ensure_gzip_ramdisk "${RAMDISK_IMAGE}" "${GZIP_RAMDISK}"; then
        echo "ERROR: unable to prepare gzip kernel and ramdisk artifacts for r8q" >&2
        exit 1
    fi
    KERNEL_IMAGE="${GZIP_KERNEL}"
    RAMDISK_IMAGE="${GZIP_RAMDISK}"
fi

# Parse config for generic parameters for the current SoC
SOC=$(tomlq -r "if .chipset then .chipset else \"${DEVICE}\" end" ${CONFIG})
DEFAULT_BOOTIMG="$(tomlq -r '.bootimg' "${CONFIG}")"
MKBOOTIMG_ARGS="$(bootimg_offsets "${DEFAULT_BOOTIMG}")"
DEFAULT_BOOTSIZE="$(echo "${DEFAULT_BOOTIMG}" | jq -r 'if .bootsize then .bootsize else "" end' -)"

for i in $(seq 0 $(tomlq -r '.device | length - 1' "${CONFIG}")); do
    # Parse device-specific parameters
    VENDOR=$(tomlq -r ".device[$i].vendor" ${CONFIG})
    MODEL=$(tomlq -r ".device[$i].model" ${CONFIG})
    VARIANT=$(tomlq -r "if .device[$i].variant then .device[$i].variant else \"\" end" ${CONFIG})
    DEVICE_SOC=$(tomlq -r "if .device[$i].chipset then .device[$i].chipset else \"${SOC}\" end" ${CONFIG})
    DTB_VENDOR=$(tomlq -r "if .device[$i].dtb_vendor then .device[$i].dtb_vendor else \"${VENDOR}\" end" ${CONFIG})
    DTB_MODEL=$(tomlq -r "if .device[$i].dtb_model then .device[$i].dtb_model else \"${MODEL}\" end" ${CONFIG})
    DTB_VARIANT=$(tomlq -r "if .device[$i].dtb_variant then .device[$i].dtb_variant else \"${VARIANT}\" end" ${CONFIG})
    DEVICE_DTB=$(tomlq -r "if .device[$i].dtb then .device[$i].dtb else \"\" end" "${CONFIG}")
    APPEND=$(tomlq -r "if .device[$i].append then .device[$i].append else \"\" end" ${CONFIG})
    APPEND_DTB_TO_KERNEL=$(tomlq -r "if .device[$i].append_dtb_to_kernel == false then \"false\" else \"true\" end" "${CONFIG}")
    USE_UNILOADER=$(tomlq -r "if .device[$i].use_uniloader == true then \"true\" else \"false\" end" "${CONFIG}")
    DTB_MODEL_FALLBACKS=$(tomlq -r "if .device[$i].dtb_model_fallbacks then .device[$i].dtb_model_fallbacks[] else empty end" ${CONFIG})
    # Extract device-specific bootimg parameters in JSON format for processing by `bootimg_offsets()`
    DEVICE_BOOTIMG=$(tomlq -r "if .device[$i].bootimg then .device[$i].bootimg else \"\" end" ${CONFIG})

    CMDLINE="mobile.qcomsoc=qcom/${DEVICE_SOC} mobile.vendor=${VENDOR} mobile.model=${MODEL}"
    if [ "${VARIANT}" ]; then
        CMDLINE="${CMDLINE} mobile.variant=${VARIANT}"
        FULLMODEL="${MODEL}-${VARIANT}"
    else
        FULLMODEL="${MODEL}"
    fi
    if [ "${DTB_VARIANT}" ]; then
        DTB_FULLMODEL="${DTB_MODEL}-${DTB_VARIANT}"
    else
        DTB_FULLMODEL="${DTB_MODEL}"
    fi
    if [ -n "${DEVICE_DTB}" ]; then
        DTB_NAME="${DEVICE_DTB#qcom/}"
    else
        DTB_NAME="${DEVICE_SOC}-${DTB_VENDOR}-${DTB_FULLMODEL}.dtb"
    fi
    DTB_NAMES="${DTB_NAME}"
    for fallback_model in ${DTB_MODEL_FALLBACKS}; do
        if [ "${DTB_VARIANT}" ]; then
            fallback_fullmodel="${fallback_model}-${DTB_VARIANT}"
        else
            fallback_fullmodel="${fallback_model}"
        fi
        fallback_name="${DEVICE_SOC}-${DTB_VENDOR}-${fallback_fullmodel}.dtb"
        if [ "${fallback_name}" != "${DTB_NAME}" ]; then
            DTB_NAMES="${DTB_NAMES} ${fallback_name}"
        fi
    done

    LOGLEVEL="quiet"
    # Include additional cmdline args if specified
    if [ "${APPEND}" ]; then
        CMDLINE="${CMDLINE} ${APPEND}"
        case " ${APPEND} " in
            *" quiet "*|*" loglevel="*)
                LOGLEVEL=""
                ;;
            *" console="*)
                LOGLEVEL="loglevel=7"
                ;;
        esac
    fi

    # Avoid overriding an explicit rw/ro setting from device append args
    ROOT_MODE="ro"
    case " ${CMDLINE} " in
        *" rw "*|*" ro "*)
            ROOT_MODE=""
            ;;
    esac
    SPLASH_ARG="splash"
    case " ${CMDLINE} " in
        *" plymouth.enable=0 "*|*" splash "*)
            SPLASH_ARG=""
            ;;
    esac
    ROOT_ARGS="mobile.root=${ROOTPART}"
    if [ "${USE_UNILOADER}" = "true" ] || [ "${DEVICE}" = "gts8wifi" ]; then
        case " ${CMDLINE} " in
            *" root="*)
                if [ "${DEVICE}" = "gts8wifi" ]; then
                    ROOT_ARGS=""
                fi
                ;;
            *)
                ROOT_ARGS="${ROOT_ARGS} root=${ROOTPART}"
                ;;
        esac
    fi
    if [ -n "${ROOT_ARGS}" ]; then
        FINAL_CMDLINE="${ROOT_ARGS} ${CMDLINE} init=/sbin/init"
    else
        FINAL_CMDLINE="${CMDLINE} init=/sbin/init"
    fi
    if [ -n "${ROOT_MODE}" ]; then
        FINAL_CMDLINE="${FINAL_CMDLINE} ${ROOT_MODE}"
    fi
    if [ -n "${LOGLEVEL}" ]; then
        FINAL_CMDLINE="${FINAL_CMDLINE} ${LOGLEVEL}"
    fi
    if [ -n "${SPLASH_ARG}" ]; then
        FINAL_CMDLINE="${FINAL_CMDLINE} ${SPLASH_ARG}"
    fi

    if [ "${DEVICE_BOOTIMG}" ]; then
        BOOTIMG_ARGS="$(bootimg_offsets "${DEVICE_BOOTIMG}")"
        BOOTSIZE="$(echo "${DEVICE_BOOTIMG}" | jq -r 'if .bootsize then .bootsize else "" end' -)"
    else
        BOOTIMG_ARGS="${MKBOOTIMG_ARGS}"
        BOOTSIZE="${DEFAULT_BOOTSIZE}"
    fi

    KERNEL_ARG="${KERNEL_IMAGE}"
    USE_RAMDISK_ARG="true"
    if [ "${USE_UNILOADER}" = "true" ]; then
        # Samsung Qualcomm targets boot uniLoader (which embeds uncompressed
        # Image + mainline DTB + initramfs) in the --kernel slot so ABL never
        # merges stock DTBOs onto our mainline DTB.
        UNILOADER_BIN="/usr/sbin/uniLoader"
        if [ ! -s "${UNILOADER_BIN}" ]; then
            echo "ERROR: ${FULLMODEL} requires uniLoader at ${UNILOADER_BIN}, but it is missing or empty" >&2
            exit 1
        fi
        KERNEL_ARG="${UNILOADER_BIN}"
        USE_RAMDISK_ARG="false"
    fi
    if echo "${BOOTIMG_ARGS}" | grep -q "dtb_offset"; then
        DTB_FILE=""
        for dtb_name in ${DTB_NAMES}; do
            if DTB_FILE="$(resolve_dtb_path "${dtb_name}")"; then
                break
            fi
        done
        if [ -z "${DTB_FILE}" ]; then
            if [ "${DEVICE}" = "r8q" ] || [ "${DEVICE}" = "gts8wifi" ]; then
                echo "ERROR: unable to locate DTB artifact for ${FULLMODEL}; tried ${DTB_NAMES}" >&2
                exit 1
            fi
            echo "WARN: unable to locate DTB artifact for ${FULLMODEL}; tried ${DTB_NAMES}; skipping boot image generation"
            continue
        fi
        BOOTIMG_ARGS="${BOOTIMG_ARGS} --dtb ${DTB_FILE}"
        if [ "${USE_UNILOADER}" != "true" ] && [ "${APPEND_DTB_TO_KERNEL}" = "true" ]; then
            KERNEL_DTB="${WORKDIR}/kernel-dtb-${FULLMODEL}"
            cat "${KERNEL_IMAGE}" "${DTB_FILE}" > "${KERNEL_DTB}"
            KERNEL_ARG="${KERNEL_DTB}"
        fi
    fi

    echo "Creating boot image for ${FULLMODEL}..."

    # Create the bootimg as it's the only format recognized by the Android bootloader
    OUTPUT="./bootimg-${FULLMODEL}"
    if [ "${USE_RAMDISK_ARG}" = "true" ]; then
        RAMDISK_ARGS="--ramdisk ${RAMDISK_IMAGE}"
    else
        RAMDISK_ARGS=""
    fi
    if [ "${DEVICE}" = "r8q" ] || [ "${DEVICE}" = "gts8wifi" ]; then
        rm -f "${OUTPUT}"
        if ! mkbootimg -o "${OUTPUT}" ${BOOTIMG_ARGS} \
            --kernel "${KERNEL_ARG}" ${RAMDISK_ARGS} \
            --cmdline "${FINAL_CMDLINE}"; then
            echo "ERROR: mkbootimg failed for ${DEVICE}" >&2
            exit 1
        fi
        if [ ! -s "${OUTPUT}" ]; then
            echo "ERROR: mkbootimg did not produce a boot image for ${DEVICE}" >&2
            exit 1
        fi
    else
        mkbootimg -o "${OUTPUT}" ${BOOTIMG_ARGS} \
            --kernel "${KERNEL_ARG}" ${RAMDISK_ARGS} \
            --cmdline "${FINAL_CMDLINE}"
    fi

    if [ -n "${BOOTSIZE}" ] && [ "${BOOTSIZE}" -gt 0 ]; then
        ACTUAL_SIZE="$(wc -c < "${OUTPUT}" | tr -d '[:space:]')"
        if [ "${ACTUAL_SIZE}" -gt "${BOOTSIZE}" ]; then
            echo "ERROR: generated boot image ${OUTPUT} (${ACTUAL_SIZE} bytes) exceeds configured bootsize (${BOOTSIZE} bytes)" >&2
            exit 1
        fi
    fi
done
