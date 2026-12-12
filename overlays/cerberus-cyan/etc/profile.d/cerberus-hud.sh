# Show the Cerberus HUD on interactive login shells; opt out with: touch ~/.nohud
case "$-" in *i*) [ -x /usr/local/bin/cerberus-hud ] && [ ! -e "$HOME/.nohud" ] && [ -t 1 ] && /usr/local/bin/cerberus-hud ;; esac
