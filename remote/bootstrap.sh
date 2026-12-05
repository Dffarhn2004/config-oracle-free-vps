#!/usr/bin/env bash
set -euo pipefail
export DEBIAN_FRONTEND=noninteractive
apt-get update
apt-get install -y ca-certificates curl gnupg ufw util-linux
install -m 0755 -d /etc/apt/keyrings
curl -fsSL https://download.docker.com/linux/ubuntu/gpg | gpg --dearmor --yes -o /etc/apt/keyrings/docker.gpg
chmod a+r /etc/apt/keyrings/docker.gpg
arch="$(dpkg --print-architecture)"
codename="$(. /etc/os-release && echo "$VERSION_CODENAME")"
echo "deb [arch=${arch} signed-by=/etc/apt/keyrings/docker.gpg] https://download.docker.com/linux/ubuntu ${codename} stable" >/etc/apt/sources.list.d/docker.list
apt-get update
apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
systemctl enable --now docker
ssh_port="$(sshd -T | awk 'tolower($1)=="port" {print $2; exit}')"
ssh_port="${ssh_port:-22}"
ufw default deny incoming
ufw default allow outgoing
ufw allow "${ssh_port}/tcp"
ufw deny 3000/tcp
ufw --force enable
install -d -m 0750 /opt/waha /opt/waha/sessions /opt/waha/media
# Do not overwrite existing swap or an unrelated file. Swap is only supplemental.
mem_kb="$(awk '/^MemTotal:/ {print $2}' /proc/meminfo)"
if (( mem_kb < 4*1024*1024 )) && ! swapon --show=NAME --noheadings | grep -q .; then
  if [[ -e /swapfile ]]; then
    [[ "$(blkid -p -s TYPE -o value /swapfile || true)" == swap ]] || { echo 'Existing /swapfile is not verified swap; refusing overwrite.' >&2; exit 2; }
  else
    free_kb="$(df -Pk / | awk 'NR==2 {print $4}')"
    (( free_kb > 3*1024*1024 )) || { echo 'Insufficient free disk for swap.' >&2; exit 2; }
    umask 077
    dd if=/dev/zero of=/swapfile bs=1M count=2048 status=none
    chmod 600 /swapfile
    mkswap /swapfile
  fi
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
  sysctl -w vm.swappiness=10
  printf 'vm.swappiness=10\n' >/etc/sysctl.d/99-mibebi.conf
fi
echo 'Bootstrap complete.'
