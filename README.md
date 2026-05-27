# Quest 3 Direct Ethernet DHCP Setup

Assign a known, predictable IP address to a Meta Quest 3 connected via
Ethernet directly to a Linux PC. The DHCP server runs only on the
Quest-facing interface and does not interfere with the PC's other network
connections (router, lab network, Wi-Fi, etc.).


## Physical Setup

There are two Ethernet interfaces in the chain — the **PC side** and the
**Quest side**:

```
                    PC SIDE                            QUEST SIDE
                    ~~~~~~~                            ~~~~~~~~~~
┌──────────┐   ┌──────────────────┐  Ethernet   ┌──────────────┐   ┌──────────┐
│ Linux PC ├───┤ USB adapter      ├══ Cable  ═══┤ USB-C to     ├───┤ Quest 3  │
│          │   │ OR built-in port │             │ Ethernet     │USB│          │
│          │   │ OR PCIe card     │             │ adapter      │   │          │
└────┬─────┘   └──────────────────┘             └──────────────┘   └──────────┘
     │          MAC: saved by discover.sh        MAC: optionally sniffed
     │          (identifies the right             (pins the DHCP lease
     │           interface on the PC)              to the Quest)
     │
     │  Your other network (router, lab, etc.)
     │  Completely untouched by this setup.
  Router
```

The PC side can be any type of wired Ethernet connection — a USB adapter,
a built-in motherboard port, or a PCIe card. The Quest side is always a
USB-C to Ethernet adapter plugged into the Quest's USB-C port.

**You don't manually configure anything.** The scripts assign a static IP
to the PC side and run a DHCP server so the Quest side gets its IP
automatically.


## What Each Script Does

| Script         | What it does                                                    | Run when                         |
|----------------|-----------------------------------------------------------------|----------------------------------|
| `discover.sh`  | Lists all wired NICs (labeled USB vs PCIe), saves the PC side's MAC | Once (or when you swap hardware) |
| `setup.sh`     | Assigns PC-side IP, installs dnsmasq, starts DHCP for Quest side | Once per machine                 |
| `status.sh`    | Checks everything is working, diagnoses problems                | Any time                         |
| `teardown.sh`  | Removes the current configuration                               | Before re-running setup with new settings |
| `cleanup.sh`   | Finds ALL leftover Quest configs system-wide, lets you remove selectively | When zombie configs from old runs need cleaning |


## Quick Start

Have everything physically connected first (PC-side NIC cabled to Quest-side
adapter). Then:

```bash
sudo bash discover.sh       # find PC-side NIC, save config
sudo bash setup.sh          # configure IP + DHCP, bounce link
sudo bash status.sh         # verify everything works
ping 192.168.2.50           # talk to the Quest
```

No manual IP configuration, no Quest-side settings, no rebooting.


## Detailed Walkthrough

### Step 1: discover.sh

Lists all wired Ethernet interfaces on the PC, clearly labeled by bus type:

```
  [1]  PC-side interface : enp3s0
       PC-side bus type  : PCIe / Built-in
       ...
  [2]  PC-side interface : enxa0cec8c6203f
       PC-side bus type  : USB
       ...
```

If there's only one, it's selected automatically. If there are multiple, you
pick which one is the PC side (the one with the cable going to the Quest, not
the one going to your router). A hint is provided: the Quest-facing one will
show "Link state: up" if the cable is connected and the Quest is powered on.

It then asks for network configuration with sensible defaults:

```
  Subnet for the PC ↔ Quest link [192.168.2]:
  IP for the PC side [192.168.2.1]:
  IP for the Quest side [192.168.2.50]:
```

Press Enter to accept each default, or type your own values. The Quest-side
IP is what you'll use to communicate with the Quest in your application.

Finally, it optionally tries to detect the Quest-side adapter's MAC address
(see "Quest-side MAC Detection" below).

Everything is saved to `quest-ethernet.conf`.


### Step 2: setup.sh

Reads the saved config and does six things:

1. **Finds the PC-side NIC by MAC** — scans all interfaces for the saved MAC
   address. This works on any machine regardless of interface naming.
2. **Installs dnsmasq** — asks for confirmation before installing. If the full
   `dnsmasq` package isn't installed (many Ubuntu systems only have
   `dnsmasq-base` from NetworkManager), it installs it.
3. **Assigns a static IP to the PC side** — e.g., `192.168.2.1/24`.
4. **Configures dnsmasq** — writes a config that serves DHCP only on the
   PC-side interface. Uses `interface=` and `bind-interfaces` to ensure it
   never touches your other network.
5. **Starts dnsmasq** — enables it as a systemd service so it persists across
   reboots.
6. **Bounces the link** — takes the PC-side interface down for 2 seconds, then
   back up. This is necessary because the Quest was already connected before
   the DHCP server existed, so it already tried DHCP and timed out. The link
   bounce makes the Quest think it was just plugged in, so it retries
   immediately.

After completion, it pings the Quest to verify connectivity.


### Step 3: status.sh

Run any time to verify the full chain. It checks:

- PC-side NIC is present and detected
- Ethernet cable link is up between both sides
- PC-side IP is correctly assigned
- Link speed (useful for bandwidth-sensitive research applications)
- dnsmasq is installed, running, and targeting the correct PC-side interface
- Quest side has a DHCP lease
- Quest side responds to ping, with latency measurement
- Other network interfaces are present and unaffected


## Quest-side MAC Detection (optional)

During `discover.sh`, you're asked how long to listen for the Quest-side
adapter's MAC address. Here's what this means and when it matters.

### What the Quest-side MAC is used for

The DHCP server needs to know what IP address to hand out. There are two
modes:

**With Quest-side MAC (recommended):** The dnsmasq config contains a
`dhcp-host=` line that says "when you see a DHCP request from MAC
`00:e0:4c:68:8e:d7`, give it IP `192.168.2.50`." This is a pinned lease —
only the Quest gets that IP, and it always gets the same one.

**Without Quest-side MAC (still works fine):** The dnsmasq config uses a
`dhcp-range=` that offers a single IP (`192.168.2.50`) to any device that
requests one on the PC-side interface. Since the only device on that
interface is the Quest (it's a direct cable, not a switch), the Quest still
gets the right IP. The only difference is that the lease isn't pinned to a
specific MAC.

### When to skip detection

Skip if:
- The Quest isn't powered on or connected yet during discovery
- You don't want to wait for the sniff
- You're setting up the PC side before the Quest hardware is ready

You can always re-run `discover.sh` later to capture the Quest-side MAC,
or manually add it to `quest-ethernet.conf`:

```
QUEST_MAC="00:e0:4c:68:8e:d7"
```

Then re-run `setup.sh` to apply.

### When pinning matters

In practice, for a point-to-point cable (PC directly to Quest, no switch
or hub in between), skipping is perfectly fine. Pinning matters more if you
ever put a switch between the PC and Quest and connect multiple devices —
in that case, you'd want the Quest to always get its specific IP regardless
of request order. For a direct cable, it's a nice-to-have, not a necessity.


## What Happens After Reboot

Everything persists across reboots. `setup.sh` writes two persistent configs:

1. A **netplan** (or systemd-networkd) config file that assigns the static IP
   to the PC-side NIC on boot, matched by MAC address.
2. dnsmasq is **enabled as a systemd service**, so it starts on boot with the
   DHCP config in `/etc/dnsmasq.d/`.

When the PC boots, the PC-side NIC gets its IP automatically, dnsmasq starts,
and the Quest gets its IP via DHCP as soon as the cable is connected. You
never need to re-run any scripts after a reboot.


## Teardown vs Cleanup

There are two ways to remove the configuration, for different situations:

### teardown.sh — Remove the current config

Use `teardown.sh` when you want to undo what `setup.sh` did using your
current `quest-ethernet.conf`. For example:

- You want to change the IP addresses → run teardown, edit the config,
  run setup again.
- You're done with the Quest Ethernet link and want to remove it cleanly.
- You want to move to a different PC-side NIC → run teardown, run discover
  on the new NIC, run setup.

`teardown.sh` removes exactly the files that `setup.sh` created:
the dnsmasq config, the netplan/networkd config, and flushes the IP from
the PC-side interface. It preserves `quest-ethernet.conf` so you can re-run
setup without rediscovering.

### cleanup.sh — Find and remove everything, including leftovers

Use `cleanup.sh` when things are messy. For example:

- You ran `setup.sh` multiple times with different settings and forgot to
  run `teardown.sh` in between.
- You moved the scripts folder and now `teardown.sh` can't find the config
  it originally wrote.
- You're not sure what state the system is in and want a fresh start.

`cleanup.sh` scans the entire system for Quest-related files regardless of
what's in `quest-ethernet.conf`. It looks in:

- `/etc/dnsmasq.d/` for any Quest DHCP configs
- `/etc/netplan/` for any Quest network configs
- `/etc/systemd/network/` for any Quest networkd configs
- `/etc/dnsmasq.conf` for safety guard lines added by setup
- `/var/lib/misc/dnsmasq.leases` for DHCP lease files

It shows you everything it finds with previews, then lets you:

- **(a)** Remove all of it
- **(s)** Select specific items to remove
- **(d)** Remove all and also stop/disable the dnsmasq service entirely
- **(q)** Quit without changes


## Moving to a Different Machine

1. Copy this folder (with `quest-ethernet.conf`) to the new machine
2. Connect the **same PC-side NIC** (same hardware = same MAC)
3. Run `sudo bash setup.sh`

If using a **different** PC-side NIC, run `discover.sh` again first.
The Quest-side adapter doesn't affect portability.


## Changing the IP Addresses

Edit `quest-ethernet.conf` and change `PC_IP` and/or `QUEST_IP`, then run
`teardown.sh` followed by `setup.sh`. Defaults:

- PC side:    `192.168.2.1`
- Quest side: `192.168.2.50`
- Subnet:     `192.168.2.0/24`

Make sure this doesn't overlap with your other network. If your router uses
`192.168.2.x`, change to `10.0.99.x` or `172.16.50.x`.


## Troubleshooting

### Quest side doesn't get an IP

```bash
# Watch DHCP in real time
sudo journalctl -u dnsmasq -f

# Bounce the link to retrigger
sudo ip link set <iface> down && sleep 2 && sudo ip link set <iface> up
```

You should see DHCPDISCOVER → DHCPOFFER → DHCPREQUEST → DHCPACK in the log.
If nothing appears, the Quest isn't sending requests — check the cable and
the Quest-side USB-C adapter.

### dnsmasq won't start

```bash
sudo journalctl -u dnsmasq --no-pager -n 20
sudo ss -ulnp | grep :67    # check for conflicting DHCP server
```

### Worried about affecting the other network

dnsmasq uses `interface=` and `bind-interfaces` to bind only to the
PC-side interface's socket. Verify:

```bash
sudo ss -ulnp | grep dnsmasq
# Should show 192.168.2.1:67, NOT 0.0.0.0:67
```

### Zombie configs from old runs

If you've run setup multiple times or with different settings:

```bash
sudo bash cleanup.sh
```

This finds everything and lets you remove it selectively.


## Files Created on the System

`setup.sh` creates the following files. All are removed by `teardown.sh` or
`cleanup.sh`.

| Path                                                   | What it does                                    |
|--------------------------------------------------------|-------------------------------------------------|
| `/etc/dnsmasq.d/quest-ethernet.conf`                   | DHCP server config — tells dnsmasq to listen on the PC-side interface and hand out the Quest-side IP |
| `/etc/netplan/90-quest-ethernet.yaml`                  | Persistent static IP for the PC-side NIC (Ubuntu systems with netplan) |
| `/etc/systemd/network/90-quest-ethernet.network`       | Persistent static IP for the PC-side NIC (systems without netplan) |
| Lines appended to `/etc/dnsmasq.conf`                  | Safety guard preventing dnsmasq from serving DHCP on unlisted interfaces |
| `/var/lib/misc/dnsmasq.leases` (or similar)            | DHCP lease records (managed by dnsmasq, not directly by setup.sh) |
