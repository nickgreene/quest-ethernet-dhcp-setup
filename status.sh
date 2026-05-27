#!/usr/bin/env bash
# =============================================================================
# status.sh — Check the health of the Quest 3 Ethernet DHCP setup
#
# PHYSICAL SETUP:
#   PC ←→ PC-SIDE NIC ←[Ethernet cable]→ QUEST-SIDE ADAPTER ←[USB-C]→ Quest 3
#
# Run at any time to diagnose. No changes are made.
# Usage:  sudo bash status.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="$SCRIPT_DIR/quest-ethernet.conf"

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

pass() { echo -e "  ${GREEN}✓${NC} $1"; }
fail() { echo -e "  ${RED}✗${NC} $1"; }
warn() { echo -e "  ${YELLOW}!${NC} $1"; }

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run with sudo for full diagnostics."
    exit 1
fi

echo "============================================="
echo "  Quest 3 Ethernet — Status Check"
echo "============================================="
echo ""

# ── Config file ──────────────────────────────────────────────────────────────
echo "Config:"
if [[ -f "$CONF_FILE" ]]; then
    source "$CONF_FILE"
    pass "Config file found"
else
    fail "Config file not found. Run discover.sh first."
    exit 1
fi

# ── PC-side NIC ──────────────────────────────────────────────────────────────
echo ""
echo "PC-side NIC (${PC_ADAPTER_BUS:-unknown} — connects PC to Ethernet cable):"

IFACE=""
for iface_path in /sys/class/net/*; do
    iface=$(basename "$iface_path")
    mac=$(cat "$iface_path/address" 2>/dev/null || echo "")
    if [[ "${mac,,}" == "${PC_ADAPTER_MAC,,}" ]]; then
        IFACE="$iface"
        break
    fi
done

if [[ -n "$IFACE" ]]; then
    pass "PC-side NIC found: $IFACE (MAC: $PC_ADAPTER_MAC)"
else
    fail "PC-side NIC NOT found (MAC: $PC_ADAPTER_MAC)"
    if [[ "${PC_ADAPTER_BUS:-}" == "USB" ]]; then
        echo "       Is the PC-side USB adapter plugged into the PC?"
    else
        echo "       Is the Ethernet cable plugged into the PC's port?"
    fi
    echo ""
    exit 1
fi

# Check link state
LINK_STATE=$(cat "/sys/class/net/$IFACE/operstate" 2>/dev/null || echo "unknown")
if [[ "$LINK_STATE" == "up" ]]; then
    pass "Ethernet cable link is UP (cable connected between PC side and Quest side)"
else
    fail "Ethernet cable link is $LINK_STATE — check the cable between the two sides"
fi

# Check IP assignment on PC side
CURRENT_IP=$(ip -4 addr show "$IFACE" 2>/dev/null | grep -oP 'inet \K[\d.]+' | head -1)
if [[ "$CURRENT_IP" == "$PC_IP" ]]; then
    pass "PC-side IP: $CURRENT_IP (correct)"
elif [[ -n "$CURRENT_IP" ]]; then
    warn "PC-side IP: $CURRENT_IP (expected $PC_IP)"
else
    fail "PC-side NIC has no IP address assigned"
fi

# Check speed
SPEED=$(ethtool "$IFACE" 2>/dev/null | grep "Speed:" | awk '{print $2}' || echo "unknown")
if [[ "$SPEED" != "unknown" ]]; then
    pass "Link speed: $SPEED"
fi

# ── DHCP Server ──────────────────────────────────────────────────────────────
echo ""
echo "DHCP Server (dnsmasq — assigns IP to the Quest side):"

if command -v dnsmasq &>/dev/null; then
    pass "dnsmasq is installed"
else
    fail "dnsmasq is NOT installed — run setup.sh"
fi

if systemctl is-active --quiet dnsmasq 2>/dev/null; then
    pass "dnsmasq is running"
else
    fail "dnsmasq is NOT running"
fi

if [[ -f /etc/dnsmasq.d/quest-ethernet.conf ]]; then
    pass "DHCP config file exists"

    CONF_IFACE=$(grep "^interface=" /etc/dnsmasq.d/quest-ethernet.conf | cut -d= -f2)
    if [[ "$CONF_IFACE" == "$IFACE" ]]; then
        pass "DHCP targets PC-side interface ($IFACE) — correct"
    else
        warn "DHCP targets $CONF_IFACE but PC-side NIC is $IFACE — re-run setup.sh"
    fi
else
    fail "DHCP config not found — run setup.sh"
fi

# ── Quest-side (DHCP Lease) ──────────────────────────────────────────────────
echo ""
echo "Quest-side (USB-C adapter plugged into Quest):"

LEASE_FILE="/var/lib/misc/dnsmasq.leases"
if [[ -f "$LEASE_FILE" ]] && [[ -s "$LEASE_FILE" ]]; then
    FOUND_QUEST=false
    while read -r expiry mac ip hostname _; do
        if [[ "$ip" == "$QUEST_IP" ]]; then
            pass "Quest side has DHCP lease: $ip (MAC: $mac)"
            FOUND_QUEST=true
        else
            warn "Unknown device has lease: $ip (MAC: $mac, hostname: $hostname)"
        fi
    done < "$LEASE_FILE"
    if ! $FOUND_QUEST; then
        warn "No lease for Quest IP $QUEST_IP (Quest may not have connected yet)"
    fi
else
    warn "No active DHCP leases (Quest side may not have requested an IP yet)"
fi

# ── Connectivity ─────────────────────────────────────────────────────────────
echo ""
echo "Connectivity (PC side ↔ Quest side):"

if ping -c 1 -W 2 "$QUEST_IP" &>/dev/null; then
    pass "Quest side is reachable at $QUEST_IP"

    RTT=$(ping -c 3 -W 2 "$QUEST_IP" 2>/dev/null | tail -1 | awk -F'/' '{print $5}')
    if [[ -n "$RTT" ]]; then
        pass "Average latency: ${RTT}ms"
    fi
else
    fail "Cannot ping Quest side at $QUEST_IP"
    echo ""
    echo "    Troubleshooting:"
    echo "      - Is the Quest powered on?"
    echo "      - Is the Ethernet cable connected on both sides?"
    echo "      - Try: sudo ip link set $IFACE down && sleep 2 && sudo ip link set $IFACE up"
    echo "      - Watch DHCP: sudo journalctl -u dnsmasq -f"
fi

# ── Other networks ───────────────────────────────────────────────────────────
echo ""
echo "Other networks (should be unaffected by this setup):"

for iface_path in /sys/class/net/*; do
    iface=$(basename "$iface_path")
    [[ "$iface" == "lo" ]] && continue
    [[ "$iface" == "$IFACE" ]] && continue

    ip_addr=$(ip -4 addr show "$iface" 2>/dev/null | grep -oP 'inet \K[\d./]+' | head -1)
    if [[ -n "$ip_addr" ]]; then
        pass "$iface: $ip_addr (not managed by this setup)"
    fi
done

echo ""
echo "============================================="
echo "  Recent DHCP log entries:"
echo "============================================="
journalctl -u dnsmasq --no-pager -n 10 2>/dev/null || echo "  (no logs available)"
echo ""
