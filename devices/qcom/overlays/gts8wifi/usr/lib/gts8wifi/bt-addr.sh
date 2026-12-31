#!/bin/sh
# gts8wifi-bt-addr: provision hci0's public Bluetooth address on Galaxy Tab S8 Wi-Fi.
#
# Adapted from aaronsb/sm-x800-linux (bt-addr.sh):
# The WCN6855 Bluetooth controller has no local-bd-address in the DT and the
# bootloader supplies none, so bluetoothd reports "No default controller
# available" until userspace sets a public address via `btmgmt public-addr`.
#
# Reads the factory address read-only from the stock `efs` partition
# (bluetooth/bt_addr, first 17 chars). If efs is unavailable, falls back to a
# stable locally administered address (02:xx:xx:xx:xx:xx) derived from
# /etc/machine-id. Idempotent: exits 0 if hci0 is already configured.

set -u

TAG="gts8wifi-bt-addr"
HCI="${HCI_INDEX:-0}"
EFS_DEV="${GTS8_EFS_DEV:-/dev/disk/by-partlabel/efs}"
MNT="${GTS8_EFS_MNT:-/run/${TAG}/efs}"
MACHINE_ID_FILE="${GTS8_MACHINE_ID:-/etc/machine-id}"
BTMGMT_BIN="${GTS8_BTMGMT_BIN:-btmgmt}"
RETRIES="${GTS8_BT_RETRIES:-30}"
RETRY_DELAY="${GTS8_BT_RETRY_DELAY:-1}"
ADDR_RE='^[0-9A-Fa-f]\{2\}\(:[0-9A-Fa-f]\{2\}\)\{5\}$'

log() {
	logger -t "$TAG" "$*" 2>/dev/null || echo "$TAG: $*" >&2
}

die() {
	log "$*"
	exit 1
}

mounted() {
	grep -qs " $MNT " /proc/mounts 2>/dev/null
}

cleanup() {
	if mounted; then
		umount "$MNT" 2>/dev/null || log "warning: umount $MNT failed"
	fi
}
trap cleanup EXIT

if ! command -v "$BTMGMT_BIN" >/dev/null 2>&1; then
	log "btmgmt not installed; skipping Bluetooth address setup"
	exit 0
fi

current="$("$BTMGMT_BIN" -i "$HCI" info 2>/dev/null \
	| sed -n 's/^[[:space:]]*addr \([0-9A-Fa-f:]\{17\}\).*/\1/p' | head -n 1)"
if [ -n "$current" ] && [ "$current" != "00:00:00:00:00:00" ]; then
	log "hci$HCI already configured with $current, nothing to do"
	exit 0
fi

addr=""
source=""
if [ -d "$EFS_DEV" ] && [ -r "$EFS_DEV/bluetooth/bt_addr" ]; then
	candidate="$(head -c 17 "$EFS_DEV/bluetooth/bt_addr" 2>/dev/null)"
	if printf '%s\n' "$candidate" | grep -q "$ADDR_RE"; then
		addr="$candidate"
		source="efs directory bluetooth/bt_addr"
	fi
elif [ -e "$EFS_DEV" ]; then
	mkdir -p "$MNT"
	if mounted || mount -o ro "$EFS_DEV" "$MNT" 2>/dev/null; then
		if [ -r "$MNT/bluetooth/bt_addr" ]; then
			candidate="$(head -c 17 "$MNT/bluetooth/bt_addr" 2>/dev/null)"
			if printf '%s\n' "$candidate" | grep -q "$ADDR_RE"; then
				addr="$candidate"
				source="efs bluetooth/bt_addr"
			else
				log "efs bluetooth/bt_addr does not start with an address, ignoring"
			fi
		else
			log "efs has no bluetooth/bt_addr"
		fi
		cleanup
	else
		log "could not mount $EFS_DEV read-only"
	fi
fi

if [ -z "$addr" ]; then
	id="$(tr -cd '0-9a-fA-F' < "$MACHINE_ID_FILE" 2>/dev/null | head -c 10)"
	[ "${#id}" -eq 10 ] || die "no usable address: efs unavailable and $MACHINE_ID_FILE unreadable"
	addr="02:$(printf '%s' "$id" | sed 's/\(..\)/\1:/g; s/:$//')"
	source="machine-id fallback"
fi

printf '%s\n' "$addr" | grep -q "$ADDR_RE" \
	|| die "internal error: derived address '$addr' is malformed"

n=0
while :; do
	if out="$("$BTMGMT_BIN" -i "$HCI" public-addr "$addr" 2>&1)"; then
		log "hci$HCI public address set to $addr ($source)"
		exit 0
	fi
	n=$((n + 1))
	if [ "$n" -ge "$RETRIES" ]; then
		die "failed to set hci$HCI public address $addr ($source) after $n attempts: $(printf '%s' "$out" | tail -n 1)"
	fi
	sleep "$RETRY_DELAY"
done
