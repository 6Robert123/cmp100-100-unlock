# Proxmox VE / vfio: host-side helper

Brings a **GP100 CMP 100-100** (`10de:15c2`) that is passed through to a VM up with 12 GB
without installing anything in the guest (used with Linux and Windows guests).
Background, register tables before/after driver init and raw logs: issue #2.

`gp100_cfg1_race_host.c` is a host-side variant (v4) of
`unlock/historical/gp100_cfg1_race_optfbio.c`. The register logic (addresses, trigger, target,
LMR window) is unchanged; only host-safety changes were made (see the file header).

## WARNING: this can hang a host

On an HP Gen8 host, polling BAR0 across the vfio reset at VM start raised an **NMI and
hung the host**. Rules this kit follows, and which you must keep if you adapt it:

- never run the helper before the VM is running (`pre-start`/`post-stop` kill it);
- `--quiet S` keeps BAR0 untouched while the guest firmware resets the card;
- the helper checks a reset gate (card COMMAND, upstream Secondary Bus Reset, upstream DLLLA)
  before every BAR0 access and polls every `--period-us` instead of a tight loop;
- do not reboot the guest from inside while armed. An in-guest reboot resets the card and it
  returns with 6 GB. Use `qm stop` / `qm start`.

Not verified here: other host platforms; Windows guests under a memory test (only the Linux
guest was memtested: `PASS_FULL`, no AER). Reports are welcome.

## Build

The binary is not shipped; build and pin your own:

```sh
gcc -O2 -Wall -Wextra -o gp100_cfg1_race_host gp100_cfg1_race_host.c
sha256sum gp100_cfg1_race_host
```

## Automatic: hookscript

```sh
install -D -m 0755 gp100_cfg1_race_host /usr/local/lib/cmp100/gp100_cfg1_race_host
install -m 0755 cmp100-hook.sh /var/lib/vz/snippets/cmp100-hook.sh
cat > /etc/default/cmp100 <<EOF
BDF=0000:XX:00.0
HELPER_SHA=$(sha256sum /usr/local/lib/cmp100/gp100_cfg1_race_host | cut -d' ' -f1)
EOF
qm set <vmid> --hookscript local:snippets/cmp100-hook.sh
```

In `post-start` the hook starts the helper as a transient systemd unit
(`journalctl -u cmp100-helper-<vmid>`); it always exits 0 and never blocks `qm start`.
Tunables in `/etc/default/cmp100`: `QUIET` (10), `TIMEOUT` (120), `PERIOD_US` (200), `TARGET`.

## Manual: `host-run.sh`

With the VM already running: `./host-run.sh 0000:XX:00.0 [TIMEOUT_S] [VMID]` (root). It prints
a read-only preflight, refuses if no running VM holds the card, and logs to
`/root/cmp100-host-<time>/helper.log`. Exit codes: 0 HIT, 3 timeout, 2 cannot map BAR0,
4 card not responding / gate closed at arming. The kernel may need `iomem=relaxed` for BAR0
access from userspace (the preflight reports it).

After the helper reports HIT, load the NVIDIA driver in the guest and verify the memory range
as described in `CONTRIBUTING.md`; `nvidia-smi` capacity alone is not sufficient.

## PCIe Gen2 and link width (EXPERIMENTAL)

Optional host-side scripts that take the passed-through card from the stock **Gen1 x1** to
**Gen2 x8** (the limit of the x8 slot on the test host; Gen3 stays closed). Nothing is installed in
the guest, so it works for a Windows VM. Results, register values, negative trials and logs:
issue #5 (and #2 for Gen2 x1).

| Step | Link | H2D / D2H (Linux guest, pinned, 64 MiB) |
|---|---|---|
| stock | Gen1 x1 | 207.5 / 209.0 MB/s |
| Gen2 recipe + 2 retrains | Gen2 x1 | 416.7 / 418.4 MB/s |
| manual early width + Gen2 (field value 4) | Gen2 x4 | author-reported VM trial on a card with all lane capacitors; throughput and memory test not done; new hook option not hardware tested |
| early width + Gen2 (`WIDTH_FIELD=16`) | Gen2 x8 | author-reported VM trial in an x8 slot; memory test at Gen2 x8 not done |

### How it works

1. **Speed.** After the guest NVIDIA driver has finished its init, write the live Gen2 recipe of
   `skbskhud/p104-unlock-v3` (P104-100) to BAR0: `0x8872C=6` first, then `0x2241C`, `0x8841C`,
   `0x8C040[19:18]`, `0x8C1C0[19:16]`, `0x88610`, `0x880A8` (`host-gen2-apply.sh`). The card then
   advertises 5 GT/s. Retrain the upstream root port with target speed 5 GT/s **twice**: the first
   Retrain Link leaves the link at Gen1, the second one gives Gen2 (`host-gen2-retrain.sh`).
   Written before or during the driver init, the recipe is rolled back by the driver.
2. **Width.** `0x8C040[31:27]` is the advertised width (`1` on the CMP, `4` on P104-100,
   `16` on P100). The driver init does not change this field. A Retrain Link never changes the width;
   only a full retraining (Link Disable on the upstream port) does. Which value trains to what depends
   on when it is written:
   - x16 advertised **before** the guest driver loads -> x8 (slot limit);
   - x4 advertised before or after the driver init -> x4 (the x4 trial is reported from a VM);
   - x16 advertised **after** the driver init on a running VM -> x1.

   The reported automatic x8 route sets width before the guest driver loads. The manual VM x4
   trial also trained x4 after init, but the Windows guest rebooted on resume. So `host-gen2-boot.sh` (hook
   option `WIDTH_EARLY=1`) pauses the VM right after `qm start`, waits for the vfio resets, checks the
   card is in the pre-init state, writes the selected `WIDTH_FIELD` to `0x8C040[31:27]`, cycles Link Disable
   (`host-gen2-linkcycle.sh`), resumes the VM, starts the 12 GB helper and finally runs step 1. In the reported
   x8-slot trial, `WIDTH_FIELD=16` resulted in **Gen2 x8**. `WIDTH_FIELD=4` is an optional experimental VM
   path; the manual VM report says Gen2 x4 trained on a card with all lane capacitors, but gives no
   x4 bandwidth or memory-test result. This new x4 hook option has not been run on hardware.

   **Native x4 is not verified.** The x4 observation is from a Proxmox VM on one HP Gen8 host; do not treat it
   as evidence that the same option works in a native boot.

Observed on the test host (HP ProLiant Gen8, Proxmox VE, Windows VM, cold `qm start`): 12 GB + Gen2 x8
68 s after `qm start`, no manual steps, repeated on many cold starts without failures; GPU-Z shows PCIe 2.0 x8 and 12 GB; under graphics load
(Unigine Superposition) no link drops, no AER (CESta/UESta on both ends), no iLO IML entries.
Gen2 x1 was also stable in a Linux guest under ~107 GB of copies.

### WARNINGS

- **Never take the link down under a running guest.** On the HP host a Link Disable cycle on a running
  VM gave an uncorrectable error on the root port (Completion Timeout + Unexpected Completion), a firmware
  NMI (IOCK), and the card lost its state (Windows showed 0 MB until `qm stop` / `qm start`). With the
  VM paused there were no errors. `host-gen2-linkcycle.sh` refuses unless the VM (`VMID`) is paused.
- **Change the width only before the guest driver loads.** A Windows guest rebooted after its link was
  widened under the loaded driver (the link was cycled while the VM was paused).
- The recipe touches `0x8872C` (`XVE_FUSE_OVERRIDE`). It is a volatile mirror register, not a fuse:
  `qm stop` / `qm start` resets everything. Nothing here burns fuses or writes the SPI flash.
- Retraining a root port may raise AER / NMI on other platforms. Tested on one host and one card.
- An in-guest reboot resets the card to 6 GB Gen1 x1 and does not call the hook: use `qm stop` / `qm start`.
- `host-gen2-boot.sh` pauses the VM for ~10 s during the boot and always resumes it (trap). If a VM ever
  stays paused: `qm resume <vmid>`.

### Install

```sh
gcc -O2 -Wall -Wextra -o bar0-probe bar0-probe.c
install -m 0755 bar0-probe host-gen2-boot.sh host-gen2-apply.sh host-gen2-retrain.sh \
  host-gen2-linkcycle.sh /usr/local/lib/cmp100/
cat >> /etc/default/cmp100 <<EOT
GEN2=1
WIDTH_EARLY=1
# Optional experimental VM x4 path. Uncomment for x4; default is 16 (the reported x8-slot mode).
# WIDTH_FIELD=4
EOT
```

`GEN2=1` alone gives Gen2 at the stock width (x1). `WIDTH_EARLY=1` (with `GEN2=1`) adds the early
width step. `WIDTH_FIELD` defaults to 16; set it to `4` for the experimental VM x4 path described above.
Other optional settings for `host-gen2-boot.sh`: `GEN2_DEADLINE` (420 s),
`MIN_WAIT` / `MAX_WAIT` (9 / 20 s before BAR0 is touched). Logs: `journalctl -t cmp100-hook`,
`journalctl -t cmp100-gen2`, `/root/cmp100-gen2-*.log`.

### Manual use

All scripts are dry-run by default (they only read and print the plan); `--apply` writes.

```sh
# Gen2 on a running VM (guest driver loaded, VM up for >= 60 s):
VMID=<vmid> ./host-gen2-apply.sh 0000:XX:00.0            # state check + plan
VMID=<vmid> ./host-gen2-apply.sh 0000:XX:00.0 --apply    # recipe + 2 retrains

# Width, before the guest driver loads (helper/gen2 units stopped):
qm start <vmid> && qm suspend <vmid>; sleep 10
./bar0-probe 0000:XX:00.0                                # must be pre-init: 0x2241C=0x81, 0x8C040=0x08009000
./bar0-probe 0000:XX:00.0 0x8C040=0x80009000 --apply --keep
VMID=<vmid> TARGET=1 WIDTH_MIN=1 ./host-gen2-linkcycle.sh 0000:XX:00.0 --apply
qm resume <vmid>      # then the 12 GB helper, then host-gen2-apply.sh as above
```

To try the experimental x4 hook, set `WIDTH_FIELD=4` in `/etc/default/cmp100` with `GEN2=1` and
`WIDTH_EARLY=1`; the hook passes the value to `host-gen2-boot.sh`, which writes `0x8C040=0x20009000`
in the pre-init state. The same `qm suspend` requirement applies. The reported x4 trial was manual;
this hook path and native x4 remain unverified on hardware.

The test card has the AC-coupling capacitors fitted on all 16 lanes (see issue #1); it trained x8
because the slot is x8. Not verified: other hosts, an x16 slot (lanes 8-15), boards without those
capacitors, throughput at x4/x8, a memory test at Gen2 x8.
