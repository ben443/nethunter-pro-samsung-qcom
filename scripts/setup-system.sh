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

configure_phosh_dbus_dropin() {
    mkdir -p /etc/systemd/system/phosh.service.d
    cat > /etc/systemd/system/phosh.service.d/10-dbus-session.conf << 'EOF'
[Service]
# Connect phosh-session to systemd --user's D-Bus socket instead of letting it
# spawn an isolated dbus-run-session (which lacks org.freedesktop.systemd1
# required by gnome-session 51+).
Environment=DBUS_SESSION_BUS_ADDRESS=unix:path=/run/user/1000/bus
EOF
}

# Configure a single graphical session manager so greetd and phosh never conflict.
# Phosh manages its own lockscreen/session via phosh.service; only enable greetd
# when a dedicated greetd greeter (phrog/phog) is installed without phosh.
if command -v phosh-session >/dev/null 2>&1 && ! command -v phrog >/dev/null 2>&1; then
    systemctl enable phosh.service
    configure_phosh_dbus_dropin
    if [ -e /usr/lib/systemd/system/greetd.service ] || [ -e /lib/systemd/system/greetd.service ]; then
        systemctl disable greetd.service 2>/dev/null || true
        systemctl mask greetd.service 2>/dev/null || true
    fi
elif command -v greetd >/dev/null 2>&1 && (command -v phrog >/dev/null 2>&1 || command -v phog >/dev/null 2>&1); then
    systemctl enable greetd.service
    if [ -e /usr/lib/systemd/system/phosh.service ] || [ -e /lib/systemd/system/phosh.service ]; then
        systemctl disable phosh.service 2>/dev/null || true
        systemctl mask phosh.service 2>/dev/null || true
    fi
    mkdir -p /etc/systemd/system/greetd.service.d
    cat > /etc/systemd/system/greetd.service.d/10-vt-ordering.conf << 'EOF'
[Unit]
After=plymouth-quit-wait.service systemd-user-sessions.service
Conflicts=getty@tty1.service
EOF
elif command -v lightdm >/dev/null 2>&1 && command -v lomiri >/dev/null 2>&1; then
    systemctl enable lightdm.service
    for conflicting in phosh.service greetd.service; do
        if [ -e "/usr/lib/systemd/system/${conflicting}" ] || [ -e "/lib/systemd/system/${conflicting}" ]; then
            systemctl disable "${conflicting}" 2>/dev/null || true
            systemctl mask "${conflicting}" 2>/dev/null || true
        fi
    done
    mkdir -p /etc/systemd/system/lightdm.service.d
    cat > /etc/systemd/system/lightdm.service.d/10-vt-ordering.conf << 'EOF'
[Unit]
After=plymouth-quit-wait.service systemd-user-sessions.service
Conflicts=getty@tty1.service
EOF
elif command -v phosh-session >/dev/null 2>&1; then
    systemctl enable phosh.service
    configure_phosh_dbus_dropin
fi

# Enable essential services
systemctl enable bluetooth.service
systemctl enable ssh.service

# systemd-firstboot requires user input, which isn't possible
# on mobile devices
systemctl mask systemd-firstboot.service
