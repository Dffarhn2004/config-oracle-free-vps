#!/usr/bin/env bash
set -euo pipefail
size_gb="${1:-2}"
if [[ ! "$size_gb" =~ ^[1-4]$ ]]; then echo 'Swap size must be 1-4 GB.' >&2; exit 2; fi
if swapon --show=NAME --noheadings | grep -q '^/swapfile$'; then echo 'Swap already active.'; exit 0; fi
if ! fallocate -l "${size_gb}G" /swapfile; then dd if=/dev/zero of=/swapfile bs=1M count="$((size_gb*1024))" status=progress; fi
chmod 600 /swapfile
mkswap /swapfile
swapon /swapfile
grep -q '^/swapfile ' /etc/fstab || echo '/swapfile none swap sw 0 0' >>/etc/fstab
sysctl -w vm.swappiness=10
