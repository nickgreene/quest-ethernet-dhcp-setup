#!/usr/bin/env bash
# =============================================================================
# discover.sh — Identify the PC-side Ethernet adapter and save its identity
#
# PHYSICAL SETUP:
#   PC ←[USB or built-in]→ PC-SIDE NIC ←[Ethernet cable]→ QUEST-SIDE ADAPTER ←[USB-C]→ Quest 3
#
# The PC-side connection can be:
#   - A USB-to-Ethernet adapter plugged into a USB port
#   - A built-in Ethernet port on the motherboard
#   - A PCIe Ethernet card
#
# The Quest-side connection is always a USB-C to Ethernet adapter.
#
# This script finds the PC-side NIC and saves its MAC address. It also tries
# to sniff the Quest-side adapter's MAC from DHCP traffic (optional).
#
# Usage:  sudo bash discover.sh
# =============================================================================

set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
CONF_FILE="$SCRIPT_DIR/quest-ethernet.conf"

# ── Require root ──────────────────────────────────────────────────────────────
if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script with sudo."
    echo "  sudo bash $0"
    exit 1
fi

echo "============================================="
echo "  Quest 3 Ethernet — Adapter Discovery"
echo "============================================="
echo ""
echo "Looking for the PC-side Ethernet interface..."
echo "This is the port or adapter on your PC that has an"
echo "Ethernet cable going to the Quest 3."
echo ""
echo "It can be a USB adapter, a built-in port, or a PCIe card."
echo ""

# ── List all wired Ethernet interfaces ───────────────────────────────────────
# We scan every interface except loopback and wireless, then classify each
# as USB or PCIe/built-in so you can tell them apart.

declare -a NIC_IFACES=()
declare -a NIC_MACS=()
declare -a NIC_DRIVERS=()
declare -a NIC_PRODUCTS=()
declare -a NIC_BUS_TYPES=()   # "USB" or "PCIe / Built-in"

for iface_path in /sys/class/net/*; do
    iface=$(basename "$iface_path")

    # Skip loopback and wireless
    [[ "$iface" == "lo" ]] && continue
    [[ -d "$iface_path/wireless" ]] && continue

    # Must have a device backing it (filters out virtual interfaces like docker0, veth, etc.)
    [[ ! -L "$iface_path/device" ]] && continue

    mac=$(cat "$iface_path/address" 2>/dev/null || echo "unknown")
    driver=$(basename "$(readlink -f "$iface_path/device/driver" 2>/dev/null)" 2>/dev/null || echo "unknown")
    real_path=$(readlink -f "$iface_path/device")

    # Classify: USB or PCIe/built-in
    bus_type="PCIe / Built-in"
    product="unknown"

    if echo "$real_path" | grep -q "usb"; then
        bus_type="USB"
        # Try to get USB product name
        usb_dev_path=$(echo "$real_path" | grep -oP '.*/usb\d+/[\d.-]+/[\d.-]+' | head -1)
        if [[ -n "$usb_dev_path" ]] && [[ -f "$usb_dev_path/product" ]]; then
            product=$(cat "$usb_dev_path/product" 2>/dev/null || echo "unknown")
        elif [[ -f "${real_path}/../product" ]]; then
            product=$(cat "${real_path}/../product" 2>/dev/null || echo "unknown")
        fi
    else
        # For PCIe / built-in, try to get the PCI device description
        if command -v lspci &>/dev/null && [[ -f "$iface_path/device/vendor" ]]; then
            pci_slot=$(basename "$real_path")
            product=$(lspci -s "$pci_slot" 2>/dev/null | sed 's/.*: //' || echo "unknown")
        fi
    fi

    NIC_IFACES+=("$iface")
    NIC_MACS+=("$mac")
    NIC_DRIVERS+=("$driver")
    NIC_PRODUCTS+=("$product")
    NIC_BUS_TYPES+=("$bus_type")
done

if [[ ${#NIC_IFACES[@]} -eq 0 ]]; then
    echo "ERROR: No wired Ethernet interfaces found on the PC side."
    echo ""
    echo "Troubleshooting:"
    echo "  1. Is a PC-side USB Ethernet adapter plugged in?"
    echo "     Or does this PC have a built-in Ethernet port?"
    echo "  2. Run 'ip link show' to see all network interfaces."
    echo "  3. Run 'dmesg | tail -30' to check for driver errors."
    exit 1
fi

echo "Found ${#NIC_IFACES[@]} wired Ethernet interface(s) on this PC."
echo "All of these are PC-side candidates — pick the one with the cable to the Quest."
echo ""

for i in "${!NIC_IFACES[@]}"; do
    state=$(cat "/sys/class/net/${NIC_IFACES[$i]}/operstate" 2>/dev/null || echo "unknown")
    printf "  [%d]  PC-side interface : %s\n" "$((i+1))" "${NIC_IFACES[$i]}"
    printf "       PC-side bus type  : %s\n" "${NIC_BUS_TYPES[$i]}"
    printf "       PC-side MAC       : %s\n" "${NIC_MACS[$i]}"
    printf "       Driver            : %s\n" "${NIC_DRIVERS[$i]}"
    printf "       Product           : %s\n" "${NIC_PRODUCTS[$i]}"
    printf "       Link state        : %s\n" "$state"
    echo ""
done

# ── Let the user pick ─────────────────────────────────────────────────────────
if [[ ${#NIC_IFACES[@]} -eq 1 ]]; then
    CHOICE=0
    echo "Only one interface found — selecting it as the PC-side adapter."
else
    echo "Which interface is the PC-SIDE connection to the Quest?"
    echo "(This is the port/adapter with the Ethernet cable going to the Quest,"
    echo " NOT the one going to your router or lab network.)"
    echo ""
    echo "Hint: look at 'Link state' — the Quest-facing one should be 'up'"
    echo "if the cable is connected and the Quest is on."
    echo ""
    read -rp "  Selection [1-${#NIC_IFACES[@]}]: " num
    CHOICE=$((num - 1))
    if [[ $CHOICE -lt 0 || $CHOICE -ge ${#NIC_IFACES[@]} ]]; then
        echo "Invalid selection."
        exit 1
    fi
fi

SELECTED_IFACE="${NIC_IFACES[$CHOICE]}"
SELECTED_MAC="${NIC_MACS[$CHOICE]}"
SELECTED_BUS="${NIC_BUS_TYPES[$CHOICE]}"

echo ""
echo "PC-side adapter selected: $SELECTED_IFACE"
echo "  Bus type : $SELECTED_BUS"
echo "  MAC      : $SELECTED_MAC"

# ── Ask for network config (with sensible defaults) ──────────────────────────
echo ""
echo "Network configuration (press Enter to accept defaults):"
echo ""

read -rp "  Subnet for the PC ↔ Quest link [192.168.2]: " SUBNET_PREFIX
SUBNET_PREFIX="${SUBNET_PREFIX:-192.168.2}"

read -rp "  IP for the PC side [${SUBNET_PREFIX}.1]: " PC_IP
PC_IP="${PC_IP:-${SUBNET_PREFIX}.1}"

read -rp "  IP for the Quest side [${SUBNET_PREFIX}.50]: " QUEST_IP
QUEST_IP="${QUEST_IP:-${SUBNET_PREFIX}.50}"

# ── Try to discover the Quest-side adapter's MAC (optional) ──────────────────
echo ""
echo "Now trying to detect the Quest-side adapter's MAC address..."
echo "(This is the USB-C adapter plugged into the Quest.)"
echo "(Its MAC is used to pin the DHCP lease — optional but recommended.)"
echo ""
echo "This listens for DHCP requests from the Quest side."
echo "If the Quest is already on, unplug and replug the Ethernet cable to trigger one."
echo ""
read -rp "  How many seconds to listen? [default: 15, or press Enter to skip]: " SNIFF_SECONDS

QUEST_MAC=""

if [[ -z "$SNIFF_SECONDS" ]]; then
    echo "  Skipping Quest-side MAC detection."
else
    # Validate it's a number
    if ! [[ "$SNIFF_SECONDS" =~ ^[0-9]+$ ]]; then
        echo "  Invalid number — skipping Quest-side MAC detection."
        SNIFF_SECONDS=""
    fi
fi

if [[ -n "$SNIFF_SECONDS" ]] && [[ "$SNIFF_SECONDS" -gt 0 ]]; then
    # Bring up the PC-side interface temporarily to sniff for DHCP
    ip addr flush dev "$SELECTED_IFACE" 2>/dev/null || true
    ip addr add "${PC_IP}/24" dev "$SELECTED_IFACE" 2>/dev/null || true
    ip link set "$SELECTED_IFACE" up

    echo "  Listening on PC-side interface for $SNIFF_SECONDS seconds..."
    echo ""

    # Capture DHCP discover/request packets
    TCPDUMP_OUTPUT=$(timeout "$SNIFF_SECONDS" tcpdump -i "$SELECTED_IFACE" -c 1 -n -e "udp port 67 or udp port 68" 2>/dev/null || true)

    if [[ -n "$TCPDUMP_OUTPUT" ]]; then
        # Extract source MAC from the DHCP packet (should be the Quest-side adapter's MAC)
        QUEST_MAC=$(echo "$TCPDUMP_OUTPUT" | grep -oP '([0-9a-f]{2}:){5}[0-9a-f]{2}' | head -1)
        if [[ "$QUEST_MAC" == "$SELECTED_MAC" ]]; then
            # That was the PC-side MAC — grab the other one
            QUEST_MAC=$(echo "$TCPDUMP_OUTPUT" | grep -oP '([0-9a-f]{2}:){5}[0-9a-f]{2}' | sed -n '2p')
        fi
    fi

    # Clean up temporary IP
    ip addr flush dev "$SELECTED_IFACE" 2>/dev/null || true
fi

if [[ -n "$QUEST_MAC" ]]; then
    echo "Found Quest-side adapter MAC: $QUEST_MAC"
else
    if [[ -n "$SNIFF_SECONDS" ]]; then
        echo "Could not detect the Quest-side adapter's MAC."
    fi
    echo "This is fine — DHCP will serve any device on the PC-side interface."
    read -rp "  Manually enter Quest-side adapter MAC (or press Enter to skip): " QUEST_MAC
fi

# ── Save config ──────────────────────────────────────────────────────────────
cat > "$CONF_FILE" <<EOF
# Quest 3 Ethernet DHCP Configuration
# Generated by discover.sh on $(date)
#
# PHYSICAL SETUP:
#   PC ←→ PC-SIDE NIC ←[Ethernet cable]→ QUEST-SIDE ADAPTER ←[USB-C]→ Quest 3
#
# This file stores both sides' identities and the network settings.
# setup.sh reads this to configure everything.

# ── PC-SIDE (the Ethernet port/adapter on your PC) ──
# MAC is used to find the correct network interface on any machine.
PC_ADAPTER_MAC="${SELECTED_MAC}"
PC_ADAPTER_IFACE="${SELECTED_IFACE}"
PC_ADAPTER_BUS="${SELECTED_BUS}"

# ── Network settings ──
SUBNET_PREFIX="${SUBNET_PREFIX}"
PC_IP="${PC_IP}"
QUEST_IP="${QUEST_IP}"
SUBNET_MASK="255.255.255.0"

# ── QUEST-SIDE (the USB-C Ethernet adapter plugged into the Quest) ──
# MAC is used to pin the DHCP lease. Empty = serve any device on the link.
QUEST_MAC="${QUEST_MAC}"
EOF

# Clean up - remove the temporary IP
ip addr flush dev "$SELECTED_IFACE" 2>/dev/null || true

echo ""
echo "============================================="
echo "  Configuration saved to:"
echo "  $CONF_FILE"
echo "============================================="
echo ""
cat "$CONF_FILE"
echo ""
echo "Next step:  sudo bash setup.sh"
