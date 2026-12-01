#!/bin/sh
# Usage: sudo sh install.sh /path/to/codexlink-tunnel.pub
# The relay forwards TLS bytes. It has neither the gateway certificate key nor a login token.
set -eu
keyfile=${1:?Pass the public SSH tunnel key}
key=$(cat "$keyfile")
case "$key" in ssh-ed25519\ *) ;; *) echo "An Ed25519 public key is required" >&2; exit 1;; esac
[ "$(wc -l < "$keyfile")" -le 1 ]
[ "$(id -u)" -eq 0 ]
user=codexlink-tunnel
root=/etc/codexlink-relay
home=/var/lib/codexlink-tunnel
if id "$user" >/dev/null 2>&1; then
  [ "$(getent passwd "$user" | cut -d: -f6)" = "$home" ] || exit 1
else
  useradd --system --user-group --home-dir "$home" --shell /usr/sbin/nologin --create-home "$user"
fi
install -d -m 755 "$root"
install -d -m 700 -o "$user" -g "$user" "$home/.ssh"
printf 'restrict,port-forwarding,permitlisten="127.0.0.1:47824",command="/usr/sbin/nologin" %s\n' "$key" > "$home/.ssh/authorized_keys"
chown "$user:$user" "$home/.ssh/authorized_keys"
chmod 600 "$home/.ssh/authorized_keys"
cat > "$root/sshd.conf" <<'EOF'
Match User codexlink-tunnel
    AuthenticationMethods publickey
    PasswordAuthentication no
    AllowTcpForwarding remote
    AllowStreamLocalForwarding no
    PermitListen 127.0.0.1:47824
    PermitOpen none
    GatewayPorts no
    AllowAgentForwarding no
    X11Forwarding no
    PermitTTY no
    PermitTunnel no
    MaxSessions 0
EOF
# Append at EOF, preserving global directives and configuration for other users.
include="Include $root/sshd.conf"
backup=$(mktemp)
cp -p /etc/ssh/sshd_config "$backup"
if ! grep -Fxq "$include" /etc/ssh/sshd_config; then printf '\n%s\n' "$include" >> /etc/ssh/sshd_config; fi
if ! /usr/sbin/sshd -t || ! /usr/sbin/sshd -T -C user=codexlink-tunnel,host=localhost,addr=127.0.0.1 | grep -Fxq 'allowtcpforwarding remote'; then
  cp -p "$backup" /etc/ssh/sshd_config; rm -f "$backup"; exit 1
fi
rm -f "$backup"
systemctl reload ssh
proxy=/lib/systemd/systemd-socket-proxyd
[ -x "$proxy" ] || proxy=/usr/lib/systemd/systemd-socket-proxyd
test -x "$proxy"
cat >/etc/systemd/system/codexlink-relay.socket <<'EOF'
[Unit]
Description=CodexLink encrypted relay socket
[Socket]
ListenStream=0.0.0.0:47823
NoDelay=yes
[Install]
WantedBy=sockets.target
EOF
cat >/etc/systemd/system/codexlink-relay.service <<EOF
[Unit]
Description=CodexLink TLS passthrough to the home gateway
Requires=codexlink-relay.socket
[Service]
ExecStart=$proxy --connections-max=64 --exit-idle-time=60s 127.0.0.1:47824
DynamicUser=yes
NoNewPrivileges=yes
ProtectSystem=strict
ProtectHome=yes
PrivateTmp=yes
RestrictAddressFamilies=AF_INET AF_INET6
EOF
systemctl daemon-reload
systemctl enable --now codexlink-relay.socket
systemctl is-active codexlink-relay.socket
