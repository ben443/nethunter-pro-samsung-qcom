#!/bin/sh

set -e

export PATH="/sbin:/usr/sbin:${PATH}"
DEBOS_CMD=debos
if [ -z "${ARGS+x}" ]; then
    ARGS=""
fi

## NOTE: If editing below, make sure to update `./*.yml` for GitLab-CI, as it doesn't call this file (`./build.sh`)
device="r8q"
image="image"
partitiontable="gpt"
filesystem="ext4"
environment="phosh"
crypt_root=
crypt_password=
hostname="cerberus"
hostname_set=
os_edition="cerberusos"
arch="arm64"
do_compress=
family="qcom"
image_only=
installer=
zram="1"
memory=
mirror="http://http.kali.org/kali"
password=
use_docker=
username=
no_blockmap="1"
ssh=
debian_suite="kali-rolling"
suite="forky"
contrib="true"
sign=
miniramfs=
packages=""
verbose="1"

while getopts "cdDvizobsZCrR:x:S:e:H:f:g:h:m:M:O:p:P:t:u:F:" opt
do
  case "${opt}" in
    c ) crypt_root=1 ;;
    R ) crypt_password=${OPTARG} ;;
    d ) use_docker=1 ;;
    D ) debug=1 ;;
    v ) verbose=1 ;;
    e ) environment="${OPTARG}" ;;
    H ) hostname="${OPTARG}"; hostname_set=1 ;;
    i ) image_only=1 ;;
    z ) do_compress=1 ;;
    b ) no_blockmap=1 ;;
    s ) ssh=1 ;;
    o ) installer=1 ;;
    O ) os_edition="${OPTARG}" ;;
    Z ) zram=1 ;;
    f ) ftp_proxy="${OPTARG}" ;;
    h ) http_proxy="${OPTARG}" ;;
    g ) sign="${OPTARG}" ;;
    M ) mirror="${OPTARG}" ;;
    m ) memory="${OPTARG}" ;;
    p ) password="${OPTARG}" ;;
    P ) packages="${packages:+${packages} }${OPTARG}" ;;
    t ) device="${OPTARG}" ;;
    u ) username="${OPTARG}" ;;
    F ) filesystem="${OPTARG}" ;;
    x ) debian_suite="${OPTARG}" ;;
    S ) suite="${OPTARG}" ;;
    C ) contrib=1 ;;
    r ) miniramfs=1 ;;
    * )
      echo "Unknown option '${opt}'"
      exit 1
      ;;
  esac
done

case "$(printf '%s' "${os_edition}" | tr '[:upper:]' '[:lower:]')" in
  "nethunterpro"|"nethunter-pro" )
    os_edition="nethunterpro"
    [ -z "${hostname_set}" ] && hostname="kali"
    ;;
  "cerberusos"|"cerberus-os"|"cerberus" )
    os_edition="cerberusos"
    [ -z "${hostname_set}" ] && hostname="cerberus"
    ;;
  * )
    echo "Unsupported OS edition '${os_edition}' (supported: nethunterpro, cerberusOS)"
    exit 1
    ;;
esac

case "${device}" in
  "pinephone"|"pinetab"|"sunxi" )
    family="sunxi"
    ARGS="${ARGS} -t nonfree:true"
    ;;
  "pinephonepro"|"pinetab2"|"rockchip" )
    family="rockchip"
    ARGS="${ARGS} -t nonfree:true"
    ;;
  "librem5" )
    family="librem5"
    ARGS="${ARGS} -t nonfree:true"
    ;;
  "sdm845"|"sdm670"|"sm6350"|"sc7280"|"sm7150"|"sm7325"|"sm8450"|"gts8wifi"|"r8q"|"qcom-wip" )
    if [ "${device}" = "qcom-wip" ]; then
      device="wip"
    fi
    family="qcom"
    if [ "${device}" = "r8q" ] && [ "${filesystem}" = "f2fs" ]; then
      echo "WARN: The prebuilt r8q kernel package may lack CONFIG_F2FS_FS; use -F ext4 unless it was built with devices/qcom/build-kernel-r8q.sh (F2FS enabled)." >&2
    fi
    SECTSIZE="$(tomlq -r '.bootimg.pagesize' "devices/qcom/configs/${device}.toml")"
    ARGS="${ARGS} -e MKE2FS_DEVICE_SECTSIZE:${SECTSIZE} -t nonfree:true -t bootonroot:true -t imagesize:14GB"
    ;;
  "amd64"|"amd64-free" )
    arch="amd64"
    family="amd64"
    ARGS="${ARGS} -t imagesize:15GB -t installersize:10GB"
    if [ "${device}" = "amd64" ]; then
      ARGS="${ARGS} -t nonfree:true"
    fi
    ;;
  * )
    echo "Unsupported device '${device}'"
    exit 1
    ;;
esac

installfs_file="installfs-${arch}.tar.xz"

image_prefix="nethunterpro"
if [ "${os_edition}" = "cerberusos" ]; then
  image_prefix="cerberusos"
fi
image_file="${image_prefix}-$(date +%Y%m%d)-${device}-${environment}"
if [ "$installer" ]; then
  image="installer"
  image_file="${image_prefix}-$(date +%Y%m%d)-installer-${device}-${environment}"
fi

rootfs_file="rootfs-${os_edition}-${arch}-${environment}.tar.xz"
if echo "${ARGS}" | grep -q "nonfree:true"; then
  rootfs_file="rootfs-${os_edition}-${arch}-${environment}-nonfree.tar.xz"
fi

# Cleanup previous artifacts if we're not re-using them
if [ ! "${image_only}" ]; then
  rm -f "${rootfs_file}" "${installfs_file}" \
        "rootfs-${device}-${environment}.tar.xz"
fi

if [ "${use_docker}" ]; then
  DEBOS_CMD=docker
  ARGS="run --rm --interactive --tty --device /dev/kvm --workdir /recipes \
            --mount type=bind,source=$(pwd),destination=/recipes \
            --security-opt label=disable godebos/debos ${ARGS}"
fi

[ "${debug}" ] && ARGS="${ARGS} --debug-shell"
[ "${verbose}" ] && ARGS="${ARGS} --verbose"
[ "${username}" ] && ARGS="${ARGS} -t username:${username}"
# Must remain above password otherwise password will override this
[ "${crypt_password}" ] && ARGS="${ARGS} -t crypt_password:${crypt_password}"
[ "${password}" ] && ARGS="${ARGS} -t password:${password}"
[ "${ssh}" ] && ARGS="${ARGS} -t ssh:${ssh}"
[ "${environment}" ] && ARGS="${ARGS} -t environment:${environment}"
[ "${hostname}" ] && ARGS="${ARGS} -t hostname:${hostname}"
[ "${http_proxy}" ] && ARGS="${ARGS} -e http_proxy:${http_proxy}"
[ "${ftp_proxy}" ] && ARGS="${ARGS} -e ftp_proxy:${ftp_proxy}"
[ "${memory}" ] && ARGS="${ARGS} --memory ${memory}"
[ "${mirror}" ] && ARGS="${ARGS} -t mirror:${mirror}"
[ "${miniramfs}" ] && ARGS="${ARGS} -t miniramfs:true"
[ "${contrib}" ] && ARGS="${ARGS} -t contrib:true"
[ "${zram}" ] && ARGS="${ARGS} -t zram:true"
[ "${crypt_root}" ] && ARGS="${ARGS} -t crypt_root:true"

if [ -n "${ssh}" ] && [ ! -f overlays/ssh/authorized_keys ]; then
    echo "ssh selected but no authorized keys file, this won't end well"
    exit 1
fi

packages_formatted=""
if [ -n "${packages}" ]; then
  packages_formatted="$(printf '%s\n' "${packages}" | tr ', ' '\n' | LC_ALL=C sort -u | awk 'NF' | paste -sd ',' - | sed 's/,/, /g')"
fi

if [ -n "${SCRATCHPAD_DIR:-}" ]; then
  mkdir -p "${SCRATCHPAD_DIR}"
  export TMPDIR="${SCRATCHPAD_DIR}"
fi

ARGS="${ARGS} -t architecture:${arch} -t family:${family} -t device:${device} \
            -t partitiontable:${partitiontable} -t filesystem:${filesystem} \
            -t image:${image_file} -t rootfs:${rootfs_file} -t installfs:${installfs_file} \
            -t debian_suite:${debian_suite} -t suite:${suite} -t os_edition:${os_edition} \
            --scratchsize=${SCRATCHSIZE:-16G}"

run_debos() {
  if [ -n "${packages_formatted}" ]; then
    # shellcheck disable=SC2086
    ${DEBOS_CMD} ${ARGS} -t "packages:${packages_formatted}" "$@"
  else
    # shellcheck disable=SC2086
    ${DEBOS_CMD} ${ARGS} "$@"
  fi
}

if [ "$installer" ]; then
  run_debos --dry-run "rootfs-device.yaml"
fi

if [ ! "${image_only}" ] || [ ! -f "${rootfs_file}" ]; then
  # Ensure subsequent artifacts are rebuilt too
  rm -f "rootfs-${device}-${environment}.tar.xz"
  run_debos rootfs.yaml
fi

if [ "$installer" ]; then
  if [ ! "${image_only}" ] || [ ! -f "${installfs_file}" ]; then
    run_debos installfs.yaml
  fi
  if [ ! "${image_only}" ] || [ ! -f "rootfs-${device}-${environment}.tar.xz" ]; then
    run_debos "rootfs-device.yaml"
  fi
  # Convert rootfs tarball to squashfs for inclusion in the installer image
  xzcat "rootfs-${device}-${environment}.tar.xz" | tar2sqfs "rootfs-${device}-${environment}.sqfs" > /dev/null 2>&1
fi

run_debos "$image.yaml"

if [ "$installer" ]; then
  rm -f "rootfs-${device}-${environment}.sqfs"
fi

if [ ! "$no_blockmap" ] && [ -f "$image_file.img" ]; then
  bmaptool create "$image_file.img" > "$image_file.img.bmap"
fi

if [ "$do_compress" ]; then
  echo "Compressing ${image_file}..."
  [ -f "${image_file}.img" ] && xz --compress --keep --force "${image_file}.img"
  [ -f "${image_file}.rootfs.img" ] && tar cJf "${image_file}.tar.xz" "${image_file}".*.img
fi

if [ -n "$sign" ]; then
    truncate -s0 "${image_file}.sha256sums"
    if [ "$do_compress" ]; then
        extensions="img.xz tar.xz img.bmap"
    else
        extensions="*.img"
    fi

    for ext in ${extensions}; do
        for file in "${image_file}".${ext}; do
            [ -f "${file}" ] || continue
            sha256sum "${file}" >> "${image_file}.sha256sums"
        done
    done

    [ -f "${image_file}.sha256sums".asc ] && rm "${image_file}.sha256sums.asc"
    gpg -u "${sign}" --clearsign "${image_file}.sha256sums"
fi
