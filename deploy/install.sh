#!/usr/bin/env bash
# Installs or upgrades my-relay on a Linux VPS (systemd). Run as root from
# an unpacked release (my-relay-<version>-<arch>.tar.gz), or a checkout with
# the binary given as BINARY=..., which has this deploy/ directory:
#
#   sudo ./deploy/install.sh 203.0.113.7                         # IP only: self-signed certificate
#   sudo ./deploy/install.sh relay.example.com ops@example.com   # a domain: Let's Encrypt
#
# Again with a newer binary to upgrade: config, bans and certificates are
# kept.
set -euo pipefail

if [[ $EUID -ne 0 ]]; then echo "run as root" >&2; exit 1; fi
if [[ $# -lt 1 ]]; then
  echo "usage: $0 <ip>  |  $0 <hostname> <contact-email>" >&2
  exit 1
fi
HOST=$1
CONTACT=${2:-}
if [[ $HOST =~ ^[0-9]+\.[0-9]+\.[0-9]+\.[0-9]+$ || $HOST == *:* ]]; then
  MODE=ip
  [[ $HOST == *:* ]] && URL_HOST="[$HOST]" || URL_HOST=$HOST
else
  MODE=domain
  URL_HOST=$HOST
  [[ -n $CONTACT ]] || { echo "a domain needs a contact email for Let's Encrypt" >&2; exit 1; }
fi
HERE=$(cd "$(dirname "$0")" && pwd)
BINARY=${BINARY:-$HERE/../my-relay}
[[ -x $BINARY ]] || { echo "no binary at $BINARY (set BINARY=...)" >&2; exit 1; }

echo "== user and directories"
id my-relay >/dev/null 2>&1 ||
  useradd --system --no-create-home --shell /usr/sbin/nologin my-relay
install -d -m 0755 /etc/my-relay
install -d -m 0750 -o my-relay -g my-relay /var/lib/my-relay

echo "== binary"
install -m 0755 "$BINARY" /usr/local/bin/my-relay.new
mv -f /usr/local/bin/my-relay.new /usr/local/bin/my-relay
/usr/local/bin/my-relay --version

echo "== config ($MODE)"
if [[ ! -f /etc/my-relay/relay.toml ]]; then
  if [[ $MODE == ip ]]; then
    sed -e "s/^hostname = .*/hostname = \"$HOST\"/" \
        "$HERE/relay-ip.toml" > /etc/my-relay/relay.toml
  else
    sed -e "s/^hostname = .*/hostname = \"$HOST\"/" \
        -e "s/^contact = .*/contact = \"$CONTACT\"/" \
        "$HERE/relay.toml" > /etc/my-relay/relay.toml
  fi
  echo "wrote /etc/my-relay/relay.toml"
else
  echo "kept /etc/my-relay/relay.toml"
fi
[[ -f /etc/my-relay/banned.txt ]] || install -m 0644 "$HERE/banned.txt" /etc/my-relay/banned.txt

if [[ $MODE == ip ]]; then
  echo "== self-signed certificate"
  if [[ ! -f /etc/my-relay/cert.pem ]]; then
    /usr/local/bin/my-relay cert "$HOST" --out /etc/my-relay
    chown my-relay:my-relay /etc/my-relay/key.pem
    chmod 0600 /etc/my-relay/key.pem
    chmod 0644 /etc/my-relay/cert.pem
  else
    echo "kept /etc/my-relay/cert.pem (clients already trust it)"
  fi
fi

echo "== kernel buffers for QUIC"
cat > /etc/sysctl.d/90-my-relay.conf <<'EOF'
net.core.rmem_max = 7500000
net.core.wmem_max = 7500000
EOF
sysctl -q --system || true

echo "== firewall"
if command -v ufw >/dev/null && ufw status | grep -q "Status: active"; then
  ufw allow 80/tcp; ufw allow 443/tcp; ufw allow 7842/udp
elif command -v firewall-cmd >/dev/null && firewall-cmd --state >/dev/null 2>&1; then
  firewall-cmd --permanent --add-port=80/tcp --add-port=443/tcp --add-port=7842/udp
  firewall-cmd --reload
else
  echo "no active ufw/firewalld; make sure TCP 80, TCP 443, UDP 7842 are open (cloud security group too)"
fi

echo "== service"
install -m 0644 "$HERE/my-relay.service" /etc/systemd/system/my-relay.service
systemctl daemon-reload
systemctl enable my-relay >/dev/null
systemctl restart my-relay
sleep 3
systemctl --no-pager --lines=15 status my-relay || true

echo "== checks"
if curl -fsS http://127.0.0.1:9090/metrics | grep -q my_relay_admitted; then
  echo "metrics: ok"
else
  echo "metrics: not answering yet (see journalctl -u my-relay)"
fi
if [[ $MODE == ip ]]; then
  echo "relay URL: https://$URL_HOST"
  echo "from anywhere:  curl -fsS --cacert cert.pem https://$URL_HOST/healthz"
  echo "copy /etc/my-relay/cert.pem to every client: they trust the relay through it."
else
  echo "certificate: the first one comes from Let's Encrypt within a minute;"
  echo "  then  curl -fsS https://$URL_HOST/healthz  should answer from anywhere."
fi
