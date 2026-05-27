#!/usr/bin/env bash
# =============================================================================
# cleanup.sh — Find and remove leftover Quest DHCP configurations
#
# Use this when you've run setup.sh before (possibly multiple times, possibly
# with different settings) and want to find and clean up everything it left
# behind. Unlike teardown.sh (which only removes the config matching your
# current quest-ethernet.conf), this script scans the system for ALL
# Quest-related configs and lets you remove them selectively or all at once.
#
# Usage:  sudo bash cleanup.sh
# =============================================================================

set -euo pipefail

if [[ $EUID -ne 0 ]]; then
    echo "ERROR: Run this script with sudo."
    exit 1
fi

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
CYAN='\033[0;36m'
NC='\033[0m'

echo "============================================="
echo "  Quest 3 Ethernet — Cleanup"
echo "============================================="
echo ""
echo "Scanning for Quest DHCP configs left on this system..."
echo ""

# ── Collect everything ───────────────────────────────────────────────────────

declare -a FOUND_FILES=()
declare -a FOUND_DESCRIPTIONS=()

# 1. dnsmasq configs in /etc/dnsmasq.d/
if [[ -d /etc/dnsmasq.d ]]; then
    for f in /etc/dnsmasq.d/quest*.conf /etc/dnsmasq.d/*quest*.conf; do
        [[ -f "$f" ]] || continue
        FOUND_FILES+=("$f")
        iface=$(grep "^interface=" "$f" 2>/dev/null | cut -d= -f2 || echo "unknown")
        range=$(grep "^dhcp-range=" "$f" 2>/dev/null | cut -d= -f2 || echo "unknown")
        FOUND_DESCRIPTIONS+=("dnsmasq DHCP config (PC-side interface: $iface, range: $range)")
    done
fi

# 2. Netplan configs
for f in /etc/netplan/*quest*.yaml /etc/netplan/*quest*.yml; do
    [[ -f "$f" ]] || continue
    FOUND_FILES+=("$f")
    mac=$(grep "macaddress:" "$f" 2>/dev/null | awk '{print $2}' | tr -d '"' || echo "unknown")
    FOUND_DESCRIPTIONS+=("Netplan PC-side static IP config (MAC: $mac)")
done

# 3. systemd-networkd configs
for f in /etc/systemd/network/*quest*.network; do
    [[ -f "$f" ]] || continue
    FOUND_FILES+=("$f")
    mac=$(grep "MACAddress=" "$f" 2>/dev/null | cut -d= -f2 || echo "unknown")
    FOUND_DESCRIPTIONS+=("systemd-networkd PC-side static IP config (MAC: $mac)")
done

# 4. Check if dnsmasq safety guard was added to /etc/dnsmasq.conf
DNSMASQ_CONF_MODIFIED=false
if [[ -f /etc/dnsmasq.conf ]] && grep -q "Added by Quest 3" /etc/dnsmasq.conf 2>/dev/null; then
    DNSMASQ_CONF_MODIFIED=true
    FOUND_FILES+=("/etc/dnsmasq.conf [modified lines]")
    FOUND_DESCRIPTIONS+=("Safety guard lines appended to /etc/dnsmasq.conf by setup.sh")
fi

# 5. DHCP leases
LEASES_FILE="/var/lib/misc/dnsmasq.leases"
if [[ -f "$LEASES_FILE" ]] && [[ -s "$LEASES_FILE" ]]; then
    FOUND_FILES+=("$LEASES_FILE")
    lease_count=$(wc -l < "$LEASES_FILE")
    FOUND_DESCRIPTIONS+=("DHCP lease file ($lease_count active lease(s))")
fi

# ── Report findings ──────────────────────────────────────────────────────────

# Also check dnsmasq service state
DNSMASQ_RUNNING=false
DNSMASQ_ENABLED=false
if systemctl is-active --quiet dnsmasq 2>/dev/null; then
    DNSMASQ_RUNNING=true
fi
if systemctl is-enabled --quiet dnsmasq 2>/dev/null; then
    DNSMASQ_ENABLED=true
fi

if [[ ${#FOUND_FILES[@]} -eq 0 ]] && ! $DNSMASQ_RUNNING && ! $DNSMASQ_ENABLED; then
    echo -e "${GREEN}No Quest DHCP configs found. System is clean.${NC}"
    echo ""
    exit 0
fi

echo -e "${CYAN}Found the following Quest-related items:${NC}"
echo ""

for i in "${!FOUND_FILES[@]}"; do
    printf "  [%d]  %s\n" "$((i+1))" "${FOUND_FILES[$i]}"
    printf "       %s\n" "${FOUND_DESCRIPTIONS[$i]}"
    # Show file contents preview for config files
    if [[ -f "${FOUND_FILES[$i]}" ]] && [[ "${FOUND_FILES[$i]}" != *"[modified lines]"* ]]; then
        echo "       ---- preview ----"
        head -5 "${FOUND_FILES[$i]}" 2>/dev/null | sed 's/^/       /'
        echo "       ..."
    fi
    echo ""
done

if $DNSMASQ_RUNNING; then
    echo -e "  ${YELLOW}!${NC}  dnsmasq service is currently RUNNING"
fi
if $DNSMASQ_ENABLED; then
    echo -e "  ${YELLOW}!${NC}  dnsmasq service is ENABLED (starts on boot)"
fi
echo ""

# ── Ask what to do ───────────────────────────────────────────────────────────
echo "Options:"
echo "  a) Remove ALL of the above"
echo "  s) Select which items to remove"
echo "  d) Remove ALL and also stop and disable the dnsmasq service"
echo "  q) Quit without changes"
echo ""
read -rp "  Choice [a/s/d/q]: " ACTION

case "${ACTION,,}" in
    a)
        echo ""
        echo "Removing all Quest-related configs..."
        for i in "${!FOUND_FILES[@]}"; do
            file="${FOUND_FILES[$i]}"
            if [[ "$file" == *"[modified lines]"* ]]; then
                # Remove the appended safety guard lines from /etc/dnsmasq.conf
                echo "  Cleaning Quest lines from /etc/dnsmasq.conf ..."
                sed -i '/Added by Quest 3/d' /etc/dnsmasq.conf
                sed -i '/quest-ethernet.conf in \/etc\/dnsmasq.d/d' /etc/dnsmasq.conf
                # Remove trailing blank lines left behind
                sed -i -e :a -e '/^\n*$/{$d;N;ba' -e '}' /etc/dnsmasq.conf
            elif [[ "$file" == "$LEASES_FILE" ]]; then
                echo "  Clearing DHCP leases ($file) ..."
                > "$file"
            else
                echo "  Removing $file ..."
                rm -f "$file"
            fi
        done
        echo ""
        echo "Done. All Quest configs removed."
        ;;
    s)
        echo ""
        echo "Enter item numbers to remove (space-separated), or 'none' to cancel:"
        read -rp "  Items: " SELECTIONS

        if [[ "${SELECTIONS,,}" == "none" ]]; then
            echo "  No changes made."
            exit 0
        fi

        for num in $SELECTIONS; do
            idx=$((num - 1))
            if [[ $idx -ge 0 && $idx -lt ${#FOUND_FILES[@]} ]]; then
                file="${FOUND_FILES[$idx]}"
                if [[ "$file" == *"[modified lines]"* ]]; then
                    echo "  Cleaning Quest lines from /etc/dnsmasq.conf ..."
                    sed -i '/Added by Quest 3/d' /etc/dnsmasq.conf
                    sed -i '/quest-ethernet.conf in \/etc\/dnsmasq.d/d' /etc/dnsmasq.conf
                elif [[ "$file" == "$LEASES_FILE" ]]; then
                    echo "  Clearing DHCP leases ($file) ..."
                    > "$file"
                else
                    echo "  Removing $file ..."
                    rm -f "$file"
                fi
            else
                echo "  Skipping invalid item: $num"
            fi
        done
        echo ""
        echo "Done."
        ;;
    d)
        echo ""
        echo "Removing all Quest-related configs AND stopping dnsmasq..."
        for i in "${!FOUND_FILES[@]}"; do
            file="${FOUND_FILES[$i]}"
            if [[ "$file" == *"[modified lines]"* ]]; then
                echo "  Cleaning Quest lines from /etc/dnsmasq.conf ..."
                sed -i '/Added by Quest 3/d' /etc/dnsmasq.conf
                sed -i '/quest-ethernet.conf in \/etc\/dnsmasq.d/d' /etc/dnsmasq.conf
            elif [[ "$file" == "$LEASES_FILE" ]]; then
                echo "  Clearing DHCP leases ($file) ..."
                > "$file"
            else
                echo "  Removing $file ..."
                rm -f "$file"
            fi
        done
        echo "  Stopping dnsmasq ..."
        systemctl stop dnsmasq 2>/dev/null || true
        echo "  Disabling dnsmasq ..."
        systemctl disable dnsmasq 2>/dev/null || true
        echo ""
        echo "Done. All Quest configs removed and dnsmasq stopped/disabled."
        ;;
    q|*)
        echo "  No changes made."
        exit 0
        ;;
esac

# Regenerate netplan/networkd if we removed those configs
if command -v netplan &>/dev/null; then
    netplan generate 2>/dev/null || true
fi
systemctl restart systemd-networkd 2>/dev/null || true

# Restart dnsmasq if it's still enabled and has other configs
if systemctl is-enabled --quiet dnsmasq 2>/dev/null; then
    OTHER_CONFIGS=$(find /etc/dnsmasq.d/ -name '*.conf' 2>/dev/null | wc -l)
    if [[ "$OTHER_CONFIGS" -gt 0 ]]; then
        echo ""
        echo "Restarting dnsmasq (other configs still exist in /etc/dnsmasq.d/) ..."
        systemctl restart dnsmasq 2>/dev/null || true
    fi
fi

echo ""
echo "Run 'sudo bash cleanup.sh' again to verify the system is clean."
