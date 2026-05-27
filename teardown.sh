#!/usr/bin/env bash
# =============================================================================
# teardown.sh — Remove the current Quest 3 DHCP configuration
#
# This removes the specific files that setup.sh created based on your current
# quest-ethernet.conf. Use it when:
#
#   - You want to change IPs:  teardown → edit config → setup
#   - You want to switch to a different PC-side NIC:  teardown → discover → setup
#   - You're done with the Quest Ethernet link
#
# This script does NOT:
#   - Uninstall dnsmasq (you might use it for other things)
#   - Delete quest-ethernet.conf (so you can re-run setup.sh without rediscovering)
#   - Find leftover configs from previous runs with different settings
#
# If you've run setup.sh multiple times and have leftover configs, use
# cleanup.sh instead — it scans the whole system for Quest-related files.
#
# Usage:  sudo bash teardown.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="$SCRIPT_DIR/quest-ethernet.conf"
DNSMASQ_CONF="/etc/dnsmasq.d/quest-ethernet.conf"
NETPLAN_CONF="/etc/netplan/90-quest-ethernet.yaml"
NETWORKD_CONF="/etc/systemd/network/90-quest-ethernet.network"

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script with sudo."
    exit 1
fi

echo "============================================="
echo "  Quest 3 Ethernet — Teardown"
echo "============================================="
echo ""
echo "  This removes the config files created by setup.sh."
echo "  quest-ethernet.conf will be preserved for future use."
echo ""

# Load config to find the PC-side NIC
if [[ -f "$CONF_FILE" ]]; then
    source "$CONF_FILE"
    echo "  Config: PC-side NIC MAC $PC_ADAPTER_MAC"
    echo "          PC-side IP $PC_IP → Quest-side IP $QUEST_IP"
    echo ""

    # Find and flush the PC-side interface
    for iface_path in /sys/class/net/*; do
        iface=$(basename "$iface_path")
        mac=$(cat "$iface_path/address" 2>/dev/null || echo "")
        if [[ "${mac,,}" == "${PC_ADAPTER_MAC,,}" ]]; then
            echo "  Flushing IP from PC-side NIC ($iface) ..."
            ip addr flush dev "$iface" 2>/dev/null || true
            break
        fi
    done
else
    echo "  WARNING: quest-ethernet.conf not found, skipping PC-side NIC cleanup."
fi

# Remove dnsmasq DHCP config
if [[ -f "$DNSMASQ_CONF" ]]; then
    echo "  Removing DHCP config ($DNSMASQ_CONF) ..."
    rm -f "$DNSMASQ_CONF"
else
    echo "  DHCP config not found (already removed or never created)."
fi

# Restart or stop dnsmasq
OTHER_CONFIGS=$(find /etc/dnsmasq.d/ -name '*.conf' 2>/dev/null | wc -l)
if [[ "$OTHER_CONFIGS" -eq 0 ]]; then
    echo "  No other dnsmasq configs — stopping and disabling dnsmasq ..."
    systemctl stop dnsmasq 2>/dev/null || true
    systemctl disable dnsmasq 2>/dev/null || true
else
    echo "  Other dnsmasq configs exist — restarting dnsmasq without Quest config ..."
    systemctl restart dnsmasq 2>/dev/null || true
fi

# Remove persistent network config for the PC-side NIC
if [[ -f "$NETPLAN_CONF" ]]; then
    echo "  Removing netplan config ($NETPLAN_CONF) ..."
    rm -f "$NETPLAN_CONF"
    netplan generate 2>/dev/null || true
fi
if [[ -f "$NETWORKD_CONF" ]]; then
    echo "  Removing networkd config ($NETWORKD_CONF) ..."
    rm -f "$NETWORKD_CONF"
    systemctl restart systemd-networkd 2>/dev/null || true
fi

echo ""
echo "  Teardown complete."
echo ""
echo "  quest-ethernet.conf is preserved — you can re-run setup.sh"
echo "  without rediscovering the adapters."
echo ""
echo "  If you have leftover configs from previous runs:"
echo "    sudo bash cleanup.sh"
