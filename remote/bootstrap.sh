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
install -d -m 0750 /opt/waha /opt/waha/sessions
if ! swapon --show=NAME --noheadings | grep -q '^/swapfile$'; then
  if ! fallocate -l 2G /swapfile; then dd if=/dev/zero of=/swapfile bs=1M count=2048 status=progress; fi
  chmod 600 /swapfile
  mkswap /swapfile
  swapon /swapfile
  grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
fi
sysctl -w vm.swappiness=10
grep -q '^vm.swappiness=10$' /etc/sysctl.d/99-mibebi.conf 2>/dev/null || echo 'vm.swappiness=10' >/etc/sysctl.d/99-mibebi.conf
echo 'Bootstrap complete.'
