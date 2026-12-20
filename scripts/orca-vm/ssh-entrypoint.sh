#!/usr/bin/env bash
set -euo pipefail

: "${ORCA_SSH_PUBLIC_KEY:?An SSH public key is required}"
install -d -m 0700 -o node -g node /home/node/.ssh
printf '%s\n' "$ORCA_SSH_PUBLIC_KEY" > /home/node/.ssh/authorized_keys
chown node:node /home/node/.ssh/authorized_keys
chmod 0600 /home/node/.ssh/authorized_keys
install -d /run/sshd
host_key=/etc/ssh/ssh_host_ed25519_key
if [[ ! -f "$host_key" ]]; then
  ssh-keygen -q -t ed25519 -N '' -f "$host_key"
fi
exec /usr/sbin/sshd -D -e -h "$host_key"
