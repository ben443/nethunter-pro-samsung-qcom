#!/bin/sh

# Setup hostname
echo "$1" > /etc/hostname

# Brand os-release display name as CerberusLinuxOS while keeping ID=kali/ID_LIKE=debian
if [ -f /etc/os-release ]; then
    os_target="$(readlink -f /etc/os-release)"
    sed -i -E 's/^NAME=.*/NAME="CerberusLinuxOS"/; s/^PRETTY_NAME=.*/PRETTY_NAME="CerberusLinuxOS (Kali NetHunter Pro)"/' "${os_target}"
fi

# Change plymouth default theme
if [ -f /usr/share/plymouth/themes/cerberus-cyan/cerberus-cyan.plymouth ]; then
    plymouth-set-default-theme cerberus-cyan
else
    plymouth-set-default-theme kali
fi

## Enable greetd if installed
if [ -f "`which greetd`" ]; then
    systemctl enable greetd
# Enable phog greeter if package is installed
elif [ -f "`which phog`" ]; then
    systemctl enable greetd
elif [ -f "`which phosh-session`" ]; then
    systemctl enable phosh
fi

# Enable essential services
systemctl enable bluetooth.service
systemctl enable ssh.service

# systemd-firstboot requires user input, which isn't possible
# on mobile devices
systemctl mask systemd-firstboot.service
