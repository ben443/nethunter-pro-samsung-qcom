#!/usr/bin/env bash
#
# $ ./$0
# $ ./$0 -v r8q -D phosh
# $ ./$0 --legacy -t r8q -e phosh
# $ ./$0 [...] --force
# $ CONTAINER=docker ./$0
#

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

#
## Environment
#

set -euEo pipefail
trap 'cleanup' INT TERM

cd "$( dirname "$( readlink -f "${BASH_SOURCE[0]}" )" )"

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

#
## Variables
#

BUILD_SCRIPT="${BUILD_SCRIPT:-build-upstream.sh}"
CONTAINER="${CONTAINER:-}"
FORCE=0
IMAGE="${IMAGE:-kali-build/nethunter-pro-samsung-qcom}"   # Alt: docker.io/godebos/debos ~ https://hub.docker.com/r/godebos/debos ~ https://github.com/go-debos/debos
OPTS=()
SUDO=()

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

#
## Functions
#

## Output bold only if both stdout/stderr are opened on a terminal
if [ -t 1 ] && [ -t 2 ]; then
  b() { tput bold; echo -n "${*}"; tput sgr0; }
else
  b() { echo -n "${*}"; }
fi

point() { echo " * ${*}"; }
warn()  { echo "WARNING: ${*}" 1>&2; }
fail()  { echo "ERROR: ${*}"   1>&2; exit 1; }

vexec() { b "$ ${*}"; echo; exec "${@}"; }   # Last program in this script should use exec
vrun()  { b "$ ${*}"; echo;      "${@}" <&0 & child_pid=${!}; wait "${child_pid}"; }   # Backgrounded + waited on (rather than a plain foreground call) so cleanup() can kill it if we're interrupted

## Kill vrun()
cleanup() { [ -n "${child_pid:-}" ] && kill -TERM "${child_pid}" 2>/dev/null; return 0; }

build_container() {
  local _cache_args=()
  [ "${FORCE}" -eq 1 ] && _cache_args=(--no-cache)

  if [ "${FORCE}" -eq 1 ] || ! "${SUDO[@]}" "${CONTAINER}" inspect --type image "${IMAGE}" >/dev/null 2>&1; then
    vrun "${SUDO[@]}" "${CONTAINER}" build --network host "${_cache_args[@]}" --tag "${IMAGE}" .
    echo
  fi
}

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

#
## Parse & validate arguments
#

# First pass: handle wrapper-only flags (--force, --legacy) so -o/--output
# parsing below knows which build script will run (-o is --installer in build.sh).
_raw_args=()
while [ $# -gt 0 ]; do
  case "${1}" in
    --force)  FORCE=1;                shift ;;
    --legacy) BUILD_SCRIPT="build.sh"; shift ;;
    *)        _raw_args+=("${1}");    shift ;;
  esac
done

case "${BUILD_SCRIPT}" in
  build-upstream.sh|build.sh) ;;
  *) fail "Unsupported BUILD_SCRIPT '${BUILD_SCRIPT}' (expected 'build-upstream.sh' or 'build.sh')" ;;
esac

_passthrough=()
set -- "${_raw_args[@]}"
unset _raw_args
while [ $# -gt 0 ]; do
  case "${1}" in
    ## Consumed, not forwarded - the --volume below needs OUT_DIR, and it must be absolute.
    ## Only treat -o/--output as OUT_DIR when running build-upstream.sh (-o is installer mode in build.sh).
    -o|--output)
              if [ "${BUILD_SCRIPT}" = "build-upstream.sh" ]; then
                OUT_DIR="$( realpath -m -- "${2:-}" )"; shift 2
              else
                _passthrough+=("${1}"); shift
              fi ;;
    --output=*)
              if [ "${BUILD_SCRIPT}" = "build-upstream.sh" ]; then
                OUT_DIR="$( realpath -m -- "${1#*=}" )"; shift
              else
                _passthrough+=("${1}"); shift
              fi ;;
    *)        _passthrough+=("${1}"); shift ;;
  esac
done
set -- "${_passthrough[@]}"
unset _passthrough

if command -v podman >/dev/null 2>&1 && \
  { [ -z "${CONTAINER}" ] || [ "${CONTAINER}" == "podman" ]; }; then
  CONTAINER=podman

  ## We don't want stdout in the journal
  OPTS+=( --log-driver none )

  _rootless=$( "${CONTAINER}" info --format '{{.Host.Security.Rootless}}' 2>/dev/null ) || true
  if [ "${_rootless}" != "false" ]; then
    warn "${CONTAINER} is rootless (or '${CONTAINER} info' failed)"
    warn "  ${CONTAINER} info Host.Security.Rootless: '${_rootless}'"

    ## Using /dev/kvm speeds up building a lot (KVM + QEMU), otherwise its slooooow (QEMU only)
    ##   Podman can run (easy) as rootful and rootless. Rootless needs permission to access /dev/kvm
    ##   Its possible to pass the hosts groups (primary + secondary/supplementary) in order to access /dev/kvm
    ##   You have (a lot of) options with podman, one of them is crun vs runc.
    ##   Had issues (2026-06-12), runc (1.3.5+ds1-1) was silently having issues - crun (1.28-1) working
    if ! command -v crun >/dev/null 2>&1; then
      warn "rootless ${CONTAINER} + runc cannot access: /dev/kvm"
      warn "  Either: install crun (e.g. $ sudo apt install crun) or re-run with sudo (aka rootful)"
      fail "Missing 'crun', aborting"
    fi

    OPTS+=(
      --runtime crun            # runc works with rootful, crun works with rootless, in order to (correctly) pass secondary/supplementary hosts groups into container
      --userns=keep-id          # Keeps host's uid/gid, quieting fakemachine's "do not run as root" warning
      --group-add keep-groups   # Pass all host groups (e.g. kvm) into the userns (user namespace) to access /dev/kvm
    )
  fi
elif command -v docker >/dev/null 2>&1 && \
  { [ -z "${CONTAINER}" ] || [ "${CONTAINER}" == "docker" ]; }; then
  CONTAINER=docker
else
  if [ -z "${CONTAINER}" ]; then
    fail "No container engine detected, aborting"
  elif [ "${CONTAINER}" = "podman" ] || [ "${CONTAINER}" = "docker" ]; then
    fail "Requested container engine is not installed: ${CONTAINER}"
  else
    fail "Unknown CONTAINER value: ${CONTAINER}"
  fi
fi

## Permissions & security
OPTS+=(
  ## The build happens via `debos`, which uses `fakemachine` to spin up a nested QEMU/KVM VM and does the actual OS install inside that VM, not via chroot/debootstrap in this container directly.
  --cap-drop=ALL
)

## Core values
OPTS+=(
  --rm

  #--network host

  --volume "${PWD}:/build"
  --workdir /build

  ## This is for ./build-upstream.sh, so it can hand ${OUT_DIR} back to the invoking user (matters more if ran with sudo)
  --env "HOST_UID=${SUDO_UID:-$( id -u )}"
  --env "HOST_GID=${SUDO_GID:-$( id -g )}"
)

## If stdin is an option, use tty
if [ -t 0 ]; then
  OPTS+=(
    --interactive
    --tty
  )
fi

## Output artifacts location
if [ -n "${OUT_DIR:-}" ]; then
  mkdir -pv "${OUT_DIR}"
  OPTS+=(
    --volume "${OUT_DIR}:${OUT_DIR}"
    --env "OUT_DIR=${OUT_DIR}"
  )
fi

## Scratchpad for temp working artifacts - due to $TMPDIR: debos/fakemachine
if [ -n "${SCRATCHPAD_DIR:-}" ]; then
  mkdir -pv "${SCRATCHPAD_DIR}"
  OPTS+=(
    --volume "${SCRATCHPAD_DIR}:${SCRATCHPAD_DIR}"
    --env "SCRATCHPAD_DIR=${SCRATCHPAD_DIR}"
  )
fi

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

## Kernel-based Virtual Machine (KVM) - Check if virtualization extensions is enabled (in BIOS/UEFI)
[ -e /dev/kvm ] \
  || fail "Missing: /dev/kvm"

stat -c "%g" /dev/kvm \
  || fail "Cannot stat: /dev/kvm (permissions issue?)"

OPTS+=( --device /dev/kvm )

## debos's image-partition action (./image.yaml, not ./rootfs.yaml) needs these itself, in fakemachine's PreNoMachine stage (before the nested VM even starts)
_loop_sudo=()
if [ "$( id -u )" -ne 0 ]; then
  if command -v sudo >/dev/null 2>&1 && sudo -n true 2>/dev/null; then
    _loop_sudo=(sudo)
  fi
fi
"${_loop_sudo[@]}" modprobe loop 2>/dev/null || true

_loop_missing=0
for _i in $( seq 0 15 ); do
  [ -e "/dev/loop${_i}" ] && continue
  "${_loop_sudo[@]}" mknod -m 0660 "/dev/loop${_i}" b 7 "${_i}" 2>/dev/null \
    && "${_loop_sudo[@]}" chown root:disk "/dev/loop${_i}" 2>/dev/null \
    || _loop_missing=$(( _loop_missing + 1 ))
done
[ "${_loop_missing}" -eq 0 ] \
  || warn "Could not pre-create ${_loop_missing} /dev/loopN node(s) - needs root. A build will fail if every pre-existing loop device is busy"
unset _i _loop_missing _loop_sudo

[ -e /dev/loop-control ] \
  && OPTS+=( --device /dev/loop-control )

_loop_count=0
for _loopdev in /dev/loop[0-9]*; do
  [ -b "${_loopdev}" ] || continue
  case "${_loopdev##*/}" in loop*[!0-9]*) continue ;; esac
  OPTS+=( --device "${_loopdev}" )
  _loop_count=$(( _loop_count + 1 ))
done
[ "${_loop_count}" -eq 0 ] \
  && warn "No /dev/loopN devices found on the host - losetup will have nothing to attach to inside the container (try: $ sudo modprobe loop)"
unset _loopdev _loop_count

## Podman is better here, as Docker behaves a little bit different (its lacking host-uid remap)
if [ "$( id -u )" -eq 0 ] || [ "${CONTAINER}" = "docker" ]; then
  OPTS+=(
    --user "$( stat --format="%u:%g" . )"
    --group-add "$( stat -c "%g" /dev/kvm )"
  )

  [ -e /dev/loop-control ] \
    && OPTS+=( --group-add "$( stat -c "%g" /dev/loop-control )" )
fi

if [ -n "${DEBUG:-}" ]; then
  OPTS+=(
    --env "DEBUG=${DEBUG}"
  )
fi

# - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - - -

#
## Build
#

build_container

vexec "${SUDO[@]}" "${CONTAINER}" run "${OPTS[@]}" "${IMAGE}" "/build/${BUILD_SCRIPT}" "${@}"
