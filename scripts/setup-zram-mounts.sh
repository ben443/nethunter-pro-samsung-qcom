#!/bin/sh

# setup zram mounts
cat >>/etc/fstab << EOF
/dev/zram1 /tmp     ext4 defaults,strictatime,nofail,x-systemd.device-timeout=10s 0 0
/dev/zram2 /var/tmp ext4 defaults,relatime,nofail,x-systemd.device-timeout=10s 0 0
EOF
