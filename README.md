# 🔓 NVIDIA CMP 100-100 patch (GP100, Linux)

**12 GiB and PCIe Gen2 on the next boot.** Wider link (`--width`) is a separate, experimental step.

Hi, I'm **6Robert123** 👋 This is a volatile Linux patch for the NVIDIA CMP 100-100 (`10de:15c2`, GP100). SPI and VBIOS are not touched. The state is lost at power-off, and the installed boot units apply it again at every boot. This is not the GV100 CMP100-210 project.

[Русская версия](README_RU.md)

**What to download**

- **12 GiB + Gen2, current** (everything on this page), plus experimental link widening (`--width`): in the author's tests so far, stable on soldered (x16) cards, unstable on stock (x4) cards, especially in x8 slots; x4 and x1 slots not tested. Download: [ZIP of current main](https://github.com/6Robert123/cmp100-100-unlock/archive/refs/heads/main.zip) or `git clone`.
- **Experimental report, updated snapshot from December 14**: [pre-release .4](https://github.com/6Robert123/cmp100-100-unlock/releases/tag/docs-2026.12.14-gen2-x16.4). It's a report, not an install archive.
- **Intermediate, first Gen2/x16 publication from December 12**: [pre-release .3](https://github.com/6Robert123/cmp100-100-unlock/releases/tag/docs-2026.12.12-gen2-x16.3). It doesn't have the x8/x4 slot warning yet. Kept for history.
- **12 GiB only**, the tested build from November 2: [release v2026.11.02.2](https://github.com/6Robert123/cmp100-100-unlock/releases/tag/v2026.11.02.2). Kept for history.

## Link width: soldered card vs stock card

- **Card with the PCIe lane AC-coupling capacitors soldered: width works.** It runs at x16 in every x16 slot tried and at x8 in an x8 slot (one run on a soldered card; x4 slots not tried). Measured on one such card in an x16 slot: both ends `5.0 GT/s x16`, 12,288 MiB, about 5669/6107 MiB/s host-to-device/device-to-host.
- **Stock card (capacitor pads of the upper lanes empty): width can be a problem.** With the width patch it is unstable: sometimes it does not work, sometimes the link comes up x1, sometimes x4. Only lanes with capacitors can train.
- The ordinary install (without `--width`) does not change width: the card keeps the width it trained and gets 12 GiB and Gen2.

![PCIe edge with the lane coupling capacitors fitted](docs/photos/cmp100-pcie-edge-full-x16-caps.jpg)

*The row of small parts along the gold fingers is the coupling capacitors. Soldering is at your own risk. More photos: [edge close-ups](docs/PCIE_ROADMAP.md#hardware-photos-the-modded-card-used-for-the-width-experiment).*

## Known problems

- `--width`: in x8 slots it stops before the width write: BAR0 reads back as `0xffffffff`, cause unknown.
- In one boot with two cards, the width cycle left both links at x1: one card reached 12,288 MiB, the other failed in the NVIDIA driver. A full power-off brought both back to 6,144 MiB and the stock link.
- `nvidia-smi` can show Gen 1 while the link runs at 5.0 GT/s (Gen2): it samples the link before the Gen2 retrain. Trust `lspci -vv` `LnkSta` on the card and on its upstream port. An idle link can drop speed: check during a copy.
- Memory: a quick check covered 11,264 MiB with no failures. That is not a full 12 GiB test.
- The fourth HBM stack stays off. The live SM count on this configuration has not been measured again (an older check counted 48 SMs on one card).
- If a card stops answering: power the machine off fully and unplug it. Do not flash. Do not repeat the width cycle in the same boot.
- The `nvidia-smi` and NVIDIA library version must match the loaded kernel module. With a newer userspace (`Driver/library version mismatch`) the 12 GiB unit fails its check with `rc=18` even though 12 GiB is already on. Workaround: a systemd drop-in with `Environment=LD_LIBRARY_PATH=<library dir of the same version as the module>` ([#9](https://github.com/6Robert123/cmp100-100-unlock/issues/9)).

## Use the patch

Run from the directory that contains `unlock`. Do not put `sh` in front of `python3`.

List the CMP 100-100 cards (read-only):

```sh
python3 unlock/cmp100-patch
```

12 GiB and Gen2 on every CMP 100-100:

```sh
sudo python3 unlock/cmp100-patch --all
```

Only the listed addresses. A slot (upstream port) address is accepted when exactly one CMP sits behind it:

```sh
sudo python3 unlock/cmp100-patch 0000:02:00.0
sudo python3 unlock/cmp100-patch 0000:01:00.0 0000:03:00.0
```

Also try a wider link (experimental, see above). It disables the link during boot. Use it only when you can power the machine off fully:

```sh
sudo python3 unlock/cmp100-patch --all --width
sudo python3 unlock/cmp100-patch 0000:02:00.0 --width
```

Remove the boot files. The card is not reset and nothing is flashed. The current 12 GiB and link stay until the next reboot, then the card starts at 6,144 MiB and its stock width:

```sh
sudo python3 unlock/cmp100-patch --remove
```

The installer writes files and enables units only. It does not switch the cards now and does not reboot.

### Requirements

Linux x86_64 with systemd, Python 3.8+, the NVIDIA driver (`nvidia-smi`), a C compiler (`gcc` and `cc`, `build-essential` on Ubuntu), `pciutils` (`setpci`, `lspci`), `psmisc` (`fuser`), `coreutils` (`timeout`), `kmod` (`modprobe`). Kernel headers are not needed. The patch builds its small C helpers on the machine. With glibc 2.38 or newer the 12 GiB step runs the pinned helper; with older glibc (for example 2.35) it builds [`gp100_cfg1_race_optfbio.c`](unlock/historical/gp100_cfg1_race_optfbio.c) instead. The measured native run used kernel 6.8, driver 580.196.07 and that source build.

### What the install does

- Runs `unlock/cmp100-12gb.sh --install`, then `unlock/cmp100-boot --install`.
- Writes the selection to `/etc/cmp100-width.mode`: `12 all` or `12 <addresses>`; with `--width`: `16 all` or `16 <addresses>`.
- Copies files to `/usr/local/libexec/cmp100/` (`cmp100-gen2`, `cmp100-width`, `cmp100-verify` and two C sources), `/usr/local/sbin/cmp100-12gb-unlock` and `/usr/local/sbin/cmp100-status`.
- Enables four systemd units. Boot order: `cmp100-width.service` (does nothing unless the mode starts with `16`), `cmp100-12gb-unlock.service`, `cmp100-gen2.service`, `cmp100-status.service`. Only selected CMP 100-100 cards are touched.
- `cmp100-status.service` runs `cmp100-verify`: link, capacity, a short CUDA alias and copy test per card. As root it sets the power limit to 140 W for that test and restores the previous limit. Run it again with `sudo cmp100-status` (options: `--no-power`, `--no-cuda`, `--full`).
- Logs: `journalctl -b -u cmp100-width -u cmp100-12gb-unlock -u cmp100-gen2 -u cmp100-status`. The 12 GiB step also keeps a log directory `/var/log/cmp100-12gb-*`.
- `--width` per card: unbind, one reset, width write, one Link Disable on the upstream port, then 12 GiB and Gen2 on that card; the card is listed in `/run/cmp100-width.kept` so the 12 GiB unit skips it. It refuses a card that shares its upstream port, a hotplug port with `pciehp` loaded, or a busy card. If a link does not come back, the remaining cards are not tried.
- `--remove` disables and deletes these units and files, `/etc/cmp100-width.mode` and `/run/cmp100-width.kept`. Logs in `/var/log` and the checkout stay.

Short instruction in Russian: [unlock/INSTRUCT_RU.md](unlock/INSTRUCT_RU.md). Measurement notes: [English](docs/PCIE_GEN2_X16_12GIB_EN.md), [Russian check procedure](docs/PCIE_GEN2_X16_12GIB_RU.md).

## Built together 🙌

Gen2 and x16 on the CMP 100-100 are a community effort. This patch wouldn't exist without the people in the issues and PRs. Huge thanks to:

- [@NotebookKiller](https://github.com/NotebookKiller) mapped the link width register `0x8C040[31:27]` and showed that full link training has to happen before the driver loads. Got Gen2 x8 together with 12 GiB in a Proxmox VM: [issue #5](https://github.com/6Robert123/cmp100-100-unlock/issues/5), [PR #3](https://github.com/6Robert123/cmp100-100-unlock/pull/3), [PR #6](https://github.com/6Robert123/cmp100-100-unlock/pull/6). The native patch is built on that work.
- [@Anton559285](https://github.com/Anton559285) shared Gen2 patch files and test results on CMP 100-100, P104 and P102: [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1).
- [@Boring-Klaus](https://github.com/Boring-Klaus) opened [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1) about x16 and shared VBIOS and GPU-Z data.
- [@efwfwfewa151](https://github.com/efwfwfewa151) pointed us to xrip's [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock) and raised the capacitor questions.
- [@nimbler](https://github.com/nimbler) independently replicated 12 GiB: [issue #4](https://github.com/6Robert123/cmp100-100-unlock/issues/4).
- [@xrip](https://github.com/xrip) wrote [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock), which inspired ideas here.

**Who tested what**

- 6Robert123: native Gen2 x16 and 12 GiB on a soldered card in an x16 slot; on November 2, hot `--apply` on two CMPs (6144 → 12288 MiB).
- [@NotebookKiller](https://github.com/NotebookKiller): 12 GiB in a Proxmox VM, including a Windows guest ([#2](https://github.com/6Robert123/cmp100-100-unlock/issues/2)); Gen2 x8 and 12 GiB in a VM ([#5](https://github.com/6Robert123/cmp100-100-unlock/issues/5)).
- [@nimbler](https://github.com/nimbler): independent 12 GiB replication, full memory test over 11136 MiB ([#4](https://github.com/6Robert123/cmp100-100-unlock/issues/4)).
- [@Anton559285](https://github.com/Anton559285): Gen2 patch measurements on CMP 100-100, P104 and P102 ([#1](https://github.com/6Robert123/cmp100-100-unlock/issues/1)).
- [@AndreiDidWhat](https://github.com/AndreiDidWhat): native Gen2 x8 and 12 GiB on current main, card without capacitors on lanes 14–15, x16 slot ([#8](https://github.com/6Robert123/cmp100-100-unlock/issues/8)); found the `nvidia-smi` version issue ([#9](https://github.com/6Robert123/cmp100-100-unlock/issues/9)).

And thanks to everyone who tested boards, sent logs, and kept asking about this card!

The Gen2 and width code is MIT, copyright 2026 6Robert123 and NotebookKiller.

## Start here

- [Русская версия](README_RU.md)
- [12 GiB mechanism and reproducibility](docs/MEMORY_12GIB.md)
- [Single-file Linux/Ubuntu runner](unlock/README.md)
- [Gen2/x16 results and next research questions](docs/PCIE_ROADMAP.md)
- [Hardware photos of the modded card used for the width experiment](docs/PCIE_ROADMAP.md#hardware-photos-the-modded-card-used-for-the-width-experiment)
- [Corrections to historical conclusions](docs/REVIEW_CORRECTIONS.md)
- [Historical reports and captured evidence](research/INDEX.md)
- [Artifact provenance](research/PROVENANCE.jsonl)

## One file: mixed hosts and optional boot entry

The `.sh` contains the Python 3.8+ controller and pinned helper; no separate executable download is needed. Linux x86_64, NVIDIA driver and standard PCI tools are required. With glibc older than 2.38 the helper is built from the embedded source with gcc.

```sh
bash unlock/cmp100-12gb.sh --help
sudo bash unlock/cmp100-12gb.sh --check
# Explicit device-changing run, after reviewing prerequisites:
sudo bash unlock/cmp100-12gb.sh --apply
# Optional next-boot setup only; it does NOT run initialization now:
sudo bash unlock/cmp100-12gb.sh --install-boot
```

Default targets are all `10de:15c2`; optional BDFs select a subset. P100, other NVIDIA and AMD presence is allowed. The controller never unloads the shared NVIDIA modules and sends unbind/reset/config/override/bind writes only to selected CMPs. A bus-reset target sharing its reset bridge is refused. Active selected-GPU clients or unattributable shared NVIDIA clients are refused, so this does not promise uninterrupted hot operation alongside arbitrary workloads.

During `--boot`, a missing NVIDIA core may be loaded once; normal driver registration may attach other previously unbound NVIDIA devices. Already bound non-target bindings must remain unchanged. No reset/helper is directed to those other devices. [Full instructions and limits](unlock/README.md).

**A fresh two-CMP hot `--apply` hardware trial passed on 2 November 2026: both cards changed from 6144 to 12288 MiB, exit 0.** [Exact script, logs, initial noexec failure and coverage limits](validation/hardware_20261102/README.md). Mixed NVIDIA hosts and cold boot remain hardware-unvalidated. The archived service worked on the research host, but used a different global unload/reload loop. Its success is not a hardware test of this release. The source of the embedded helper is now published: [`gp100_cfg1_race_optfbio.c`](unlock/historical/gp100_cfg1_race_optfbio.c). Its functions, constants and output strings match the shipped ELF; build it yourself with `gcc -O2 -o gp100_cfg1_race gp100_cfg1_race_optfbio.c`. Byte-identical output needs the original toolchain (GCC 13.3, Ubuntu 24.04). `.legacy.c` is an older, different implementation. [Details](docs/MEMORY_12GIB.md).

## What the evidence supports

| Topic | Result | Limit |
| --- | --- | --- |
| Memory initialization | Multiple archived NVIDIA snapshots report 12,288 MiB after CFG1 initialization | Does not prove all VRAM addresses are error-free |
| CUDA memory checker | Two supplied labeled runs: `PASS_FULL`, zero reported failures, 11264 MiB each | Reserved/unallocated memory and checker device-ID association are not independently covered; [log review](validation/vram_alias_20261102/REVIEW_RU.md) |
| Native patch, soldered card | 12,288 MiB, both ends `5.0 GT/s x16`, about 5669/6107 MiB/s, `PASS_QUICK` over 11,264 MiB | Coupling capacitors required. Not a full 12 GiB test. Fourth HBM stack and the live SM count are open |
| Earlier advertised x16 | `LnkCap` changed from `00453c11` to `00453d01` in one post-init experiment | That trial still trained Gen1 x1 |
| Earlier width command | One bounded command2 timed out; 450 paired samples remained Gen1 x1 | Historical. The patch row above is the later native boot |
| SPI candidates | Deterministic operand patches, original/candidate hashes available | Not flashed; IFR execution/integrity unresolved |

## Repository boundaries

Includes research reports, limited redacted run captures, original project code and the small historical helper ELF. No NVIDIA driver/MODS distributions, credentials, or private correspondence. The only complete firmware images are the stock VBIOS references in [vbios/](vbios/README.md), which keep their board serial fields. Bring your own matching inputs for offline parsers. Historical code is evidence, not a recommended experiment queue.

## Offline checks

Run `python3 tools/check_bundle.py` to verify hashes, embedded helper identity and local documentation links. [Recorded validation](validation/OFFLINE_VALIDATION.json) includes local-only SPI rebuild checks and owner-check fixtures. These checks are offline. The separate [two-CMP hot apply trial](validation/hardware_20261102/README.md) and [supplied VRAM runs](validation/vram_alias_20261102/REVIEW_RU.md) document runtime evidence and its limits.

## Research discussions

The link patch is above. The open questions are the fourth HBM stack and the live SM count, plus a full-capacity VRAM run. Original code contributions are welcome under MIT. See [CONTRIBUTING.md](CONTRIBUTING.md). Please include failed trials and restoration status as well as successful output.

Roadmap: [ROADMAP.md](ROADMAP.md)

Original project code and documentation are licensed under [MIT](LICENSE), copyright 2026 **6Robert123**. Historical archive and embedded-helper exclusions are described in [NOTICE.md](NOTICE.md).

Identifying fields in evidence copies are redacted ([data/provenance policy](docs/DATA_POLICY.md)).

## Support the project 🐕

If this project helped you, you can toss some Dogecoin my way:

`DJtYtCiA7Q3Us3nwrH8Sj8aVNpHBhUFDxH`
