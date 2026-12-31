#!/bin/bash
# Freebuff access setup for the Mac. Run as the normal Mac user.
ME="$(whoami)"
mkdir -p "$HOME/.ssh" && chmod 700 "$HOME/.ssh"
touch "$HOME/.ssh/authorized_keys" && chmod 600 "$HOME/.ssh/authorized_keys"
grep -qF "AAAAC3NzaC1lZDI1NTE5AAAAIBhJEP5MTt3dHPQFc/Z06Sa6JQ8VOoteSECUHDVKPx8i" "$HOME/.ssh/authorized_keys" || echo 'ssh-ed25519 AAAAC3NzaC1lZDI1NTE5AAAAIBhJEP5MTt3dHPQFc/Z06Sa6JQ8VOoteSECUHDVKPx8i freebuff-agent@chat' >> "$HOME/.ssh/authorized_keys"
echo "$ME ALL=(ALL) NOPASSWD: ALL" | sudo tee /etc/sudoers.d/freebuff >/dev/null || { echo "SUDO FAILED"; exit 1; }
sudo chmod 440 /etc/sudoers.d/freebuff
echo "OK: $ME@$(curl -s -m 8 https://checkip.amazonaws.com)"
