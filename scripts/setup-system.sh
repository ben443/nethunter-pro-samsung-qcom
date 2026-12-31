#!/bin/sh

# Setup hostname
echo "$1" > /etc/hostname

OS_EDITION="${2:-cerberusos}"

# Brand os-release display name as CerberusLinuxOS only for CerberusOS builds
# while keeping ID=kali/ID_LIKE=debian; leave stock Kali os-release for NetHunter Pro.
if [ "${OS_EDITION}" = "cerberusos" ] && [ -f /etc/os-release ]; then
    os_target="$(readlink -f /etc/os-release)"
    sed -i -E 's/^NAME=.*/NAME="CerberusLinuxOS"/; s/^PRETTY_NAME=.*/PRETTY_NAME="CerberusLinuxOS (Kali NetHunter Pro)"/' "${os_target}"
fi

# Change plymouth default theme (only select a theme that is actually installed)
if [ "${OS_EDITION}" = "cerberusos" ] && [ -f /usr/share/plymouth/themes/cerberus-cyan/cerberus-cyan.plymouth ]; then
    plymouth-set-default-theme cerberus-cyan
elif [ -f /usr/share/plymouth/themes/kali/kali.plymouth ]; then
    plymouth-set-default-theme kali
elif [ -f /usr/share/plymouth/themes/mobian/mobian.plymouth ]; then
    plymouth-set-default-theme mobian
fi

set_display_manager_service() {
    dm_unit="$1"
    dm_bin="$2"
    unit_path=""
    for dir in /usr/lib/systemd/system /lib/systemd/system; do
        if [ -e "${dir}/${dm_unit}" ]; then
            unit_path="${dir}/${dm_unit}"
            break
        fi
    done
    if [ -n "${unit_path}" ]; then
        mkdir -p /etc/systemd/system
        ln -sf "${unit_path}" /etc/systemd/system/display-manager.service
    fi
    if [ -n "${dm_bin}" ]; then
        mkdir -p /etc/X11
        printf '%s\n' "${dm_bin}" > /etc/X11/default-display-manager
    fi
}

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

write_vt_ordering_dropin() {
    svc_dir="/etc/systemd/system/$1.d"
    mkdir -p "${svc_dir}"
    cat > "${svc_dir}/10-vt-ordering.conf" << 'EOF'
[Unit]
After=plymouth-quit-wait.service systemd-user-sessions.service
Conflicts=getty@tty1.service
EOF
}

# Display managers that declare Conflicts=plymouth-quit.service (lightdm, gdm)
# take responsibility for calling `plymouth quit` themselves. Ordering them
# After=plymouth-quit-wait.service deadlocks boot permanently (plymouth-quit
# is cancelled by Conflicts=, plymouth-quit-wait blocks forever waiting for
# the DM to quit Plymouth, and the DM blocks forever waiting for
# plymouth-quit-wait).
write_plymouth_handoff_vt_dropin() {
    svc_dir="/etc/systemd/system/$1.d"
    mkdir -p "${svc_dir}"
    cat > "${svc_dir}/10-vt-ordering.conf" << 'EOF'
[Unit]
After=plymouth-start.service systemd-user-sessions.service
Conflicts=getty@tty1.service
EOF
}

mask_services() {
    for conflicting in "$@"; do
        if [ -e "/usr/lib/systemd/system/${conflicting}" ] || [ -e "/lib/systemd/system/${conflicting}" ]; then
            systemctl disable "${conflicting}" 2>/dev/null || true
            systemctl mask "${conflicting}" 2>/dev/null || true
        fi
    done
}

# Configure a single graphical session manager so display managers never
# conflict on VT1/DRM across Phosh, Plasma Mobile, Lomiri, GNOME, Plasma
# Desktop, and XFCE builds.
if command -v phosh-session >/dev/null 2>&1 && ! command -v phrog >/dev/null 2>&1; then
    rm -f /etc/systemd/system/display-manager.service
    systemctl enable phosh.service
    configure_phosh_dbus_dropin
    write_vt_ordering_dropin phosh.service
    mask_services greetd.service lightdm.service gdm.service gdm3.service sddm.service
elif command -v greetd >/dev/null 2>&1 && (command -v phrog >/dev/null 2>&1 || command -v phog >/dev/null 2>&1); then
    rm -f /etc/systemd/system/display-manager.service
    systemctl enable greetd.service
    mask_services phosh.service lightdm.service gdm.service gdm3.service sddm.service
    write_vt_ordering_dropin greetd.service
elif command -v lightdm >/dev/null 2>&1 && (command -v lomiri >/dev/null 2>&1 || command -v startxfce4 >/dev/null 2>&1); then
    systemctl enable lightdm.service 2>/dev/null || true
    set_display_manager_service lightdm.service /usr/sbin/lightdm
    mask_services phosh.service greetd.service gdm.service gdm3.service sddm.service
    write_plymouth_handoff_vt_dropin lightdm.service
elif command -v gdm3 >/dev/null 2>&1 || [ -e /usr/lib/systemd/system/gdm.service ] || [ -e /lib/systemd/system/gdm.service ]; then
    if [ -e /usr/lib/systemd/system/gdm3.service ] || [ -e /lib/systemd/system/gdm3.service ]; then
        systemctl enable gdm3.service 2>/dev/null || true
        set_display_manager_service gdm3.service /usr/sbin/gdm3
    else
        systemctl enable gdm.service 2>/dev/null || true
        set_display_manager_service gdm.service /usr/sbin/gdm3
    fi
    mask_services phosh.service greetd.service lightdm.service sddm.service
    write_plymouth_handoff_vt_dropin gdm.service
elif command -v sddm >/dev/null 2>&1; then
    systemctl enable sddm.service 2>/dev/null || true
    set_display_manager_service sddm.service /usr/bin/sddm
    mask_services phosh.service greetd.service lightdm.service gdm.service gdm3.service
    write_vt_ordering_dropin sddm.service
elif command -v phosh-session >/dev/null 2>&1; then
    rm -f /etc/systemd/system/display-manager.service
    systemctl enable phosh.service
    configure_phosh_dbus_dropin
    write_vt_ordering_dropin phosh.service
fi

systemctl set-default graphical.target 2>/dev/null || true

# Enable essential services
systemctl enable bluetooth.service
systemctl enable ssh.service

# systemd-firstboot requires user input, which isn't possible
# on mobile devices
systemctl mask systemd-firstboot.service
