# 🔓 NVIDIA CMP 100-100 patch (GP100, Linux)

> ⚠️ The native width patch currently works only in x16 slots. In x8 and x4 slots it fails before the width write: BAR0 reads back as 0xffffffff, and the cause of this BAR0 loss isn't known yet. A fix is in progress. Cards without the extra capacitors top out at x4.

**The patch is ready: 12 GiB and PCIe Gen2 on the next boot.** Width is a separate step, and only in x16 slots for now.

It's experimental: 12 GiB and Gen2 are the ordinary install. The width step is verified on one soldered card so far, and there is no full memory test yet.

Hi, I'm **6Robert123** 👋 This is a volatile Linux patch for the NVIDIA CMP 100-100 (`10de:15c2`, GP100). SPI and VBIOS stay untouched. The state is lost when power is removed, and the installed patch applies again at the next boot. This is not the GV100 CMP100-210 project.

On the cards you choose, the next boot brings up **12,288 MiB** and **Gen2 (5.0 GT/s)**. The link keeps the width it already trained. Every other card is left alone. The installer does not reboot the machine.

[Русская версия](README_RU.md)

## Use the patch

Run these commands from the directory that contains `unlock`. Do not put `sh` in front of `python3`.

See the CMP 100-100 cards. This is read-only:

```sh
python3 unlock/cmp100-patch
```

Every CMP 100-100:

```sh
sudo python3 unlock/cmp100-patch --all
```

Only the addresses printed above. A slot address is accepted when exactly one CMP sits behind it:

```sh
sudo python3 unlock/cmp100-patch 0000:02:00.0
sudo python3 unlock/cmp100-patch 0000:01:00.0 0000:03:00.0
```

A wider link is a separate step. It disables the link during that boot. Run it only when you can power the machine off fully if a card stops answering:

```sh
sudo python3 unlock/cmp100-patch --all --width
sudo python3 unlock/cmp100-patch 0000:02:00.0 --width
```

Remove the boot files. The card is not reset and nothing is flashed. The current 12 GiB and link stay until the next reboot. After that reboot the card starts at 6,144 MiB and its stock width:

```sh
sudo python3 unlock/cmp100-patch --remove
```

Needs Linux x86_64, Python 3, an NVIDIA driver, `gcc`/`cc`, and the usual PCI tools. The boot patch builds its small C helpers on your machine, so a C compiler (`build-essential` on Ubuntu) has to be installed. Kernel headers are not needed. glibc 2.38 or newer runs the pinned helper. Older glibc, including 2.35, builds [`gp100_cfg1_race_optfbio.c`](unlock/historical/gp100_cfg1_race_optfbio.c) on the machine. The measured native run used kernel 6.8, driver 580.196.07, and that source build.

If the link does not come back, power the machine off fully and unplug it. Do not flash.

## Be careful with the width step

The ordinary install leaves the trained width alone. Gen2 changes speed and keeps that width. A card that already comes up at x4, x8, or x16 keeps it, and then receives 12 GiB and Gen2.

`--width` tries to train more lanes. It turns the link off and on, then restores the PCI addresses. It currently works only in x16 slots. In x8 and x4 slots it fails before the width write: BAR0 reads back as 0xffffffff. See the warning at the top.

On a later boot of two cards, a width cycle brought both links back at x1. One card reached 12,288 MiB. The other card failed inside the NVIDIA driver. A full power-off brought both cards back to 6,144 MiB and the stock link. When a card stops answering, power the machine off fully. Leave the width step for a boot where you can watch it. Do not flash, and do not repeat the cycle in the same boot.

## x16 only after the coupling capacitors

A stock CMP 100-100 leaves the upper-lane AC-coupling pads empty. Those lanes do not train, so the card comes up only as wide as the populated lanes and tops out at **x4**, even in an x16 slot. In x8 and x4 slots the native width patch doesn't work yet (see the warning at the top).

x16 was measured after those capacitors were fitted, on a card in an x16 slot: both ends at `5.0 GT/s x16`, 12,288 MiB, about 5669/6107 MiB/s host-to-device and device-to-host. The same tool on the unsoldered neighbors was about 391/398 MiB/s. A quick memory check covered 11,264 MiB with no failures. That is not a full 12 GiB test.

![PCIe edge with the lane coupling capacitors fitted](docs/photos/cmp100-pcie-edge-full-x16-caps.jpg)

*The row of small parts along the gold fingers is the coupling capacitors. x16 needs this row populated. Soldering is at your own risk, only if you are comfortable soldering. More photos are in the [edge close-ups](docs/PCIE_ROADMAP.md#hardware-photos-the-modded-card-used-for-the-width-experiment).*

## nvidia-smi can show Gen 1 while the link is Gen 2

`nvidia-smi` stores `pcie.link.gen.current` when the driver first binds. Gen2 is trained after that sample, so the tool can keep showing generation **1** while `lspci` on the card and on the upstream port both read `5.0 GT/s`. 5.0 GT/s is Gen2. Lane width is a separate field.

In the published run, `nvidia-smi` still showed generation 1, so the measured speed comes from `lspci` `LnkSta` on both ends. Trust `LnkSta`. An idle card can also drop its current speed. Check again during a copy.

## Built together 🙌

Gen2 and x16 on the CMP 100-100 are a community effort. This patch wouldn't exist without the people in the issues and PRs. Huge thanks to:

- [@NotebookKiller](https://github.com/NotebookKiller) mapped the link width register `0x8C040[31:27]` and showed that full link training has to happen before the driver loads. Got Gen2 x8 together with 12 GiB in a Proxmox VM: [issue #5](https://github.com/6Robert123/cmp100-100-unlock/issues/5), [PR #3](https://github.com/6Robert123/cmp100-100-unlock/pull/3), [PR #6](https://github.com/6Robert123/cmp100-100-unlock/pull/6). The native patch is built on that work.
- [@Anton559285](https://github.com/Anton559285) shared Gen2 patch files and test results on CMP 100-100, P104 and P102: [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1).
- [@Boring-Klaus](https://github.com/Boring-Klaus) opened [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1) about x16 and shared VBIOS and GPU-Z data.
- [@efwfwfewa151](https://github.com/efwfwfewa151) pointed us to xrip's [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock) and raised the capacitor questions.
- [@nimbler](https://github.com/nimbler) independently replicated 12 GiB: [issue #4](https://github.com/6Robert123/cmp100-100-unlock/issues/4).
- [@xrip](https://github.com/xrip) wrote [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock), which inspired ideas here.

And thanks to everyone who tested boards, sent logs, and kept asking about this card!

The Gen2 and width code is MIT, copyright 2026 6Robert123 and NotebookKiller.

## Still open: the fourth stack and the SM count

12,288 MiB is the 12 GiB bring-up. The fourth HBM stack stays off, and the live SM count on this patched configuration has not been measured again. An older check counted 48 SMs on one card. Those two questions are the next work.

## Older 12 GiB runner

The patch above is the install path. The single file below is the earlier 12 GiB initializer the patch still calls. It does not by itself choose Gen2 and width.

```sh
bash unlock/cmp100-12gb.sh --help
sudo bash unlock/cmp100-12gb.sh --check
sudo bash unlock/cmp100-12gb.sh --apply
```

Short instruction: [unlock/INSTRUCT_RU.md](unlock/INSTRUCT_RU.md) (in Russian).

Measurement notes: [English record](docs/PCIE_GEN2_X16_12GIB_EN.md), [Russian check procedure](docs/PCIE_GEN2_X16_12GIB_RU.md). Rows lower on this page that still say Gen1 x1 are earlier trials.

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

The `.sh` contains the Python 3.8+ controller and pinned helper; no separate executable download is needed. Linux x86_64, glibc >=2.38, NVIDIA driver and standard PCI tools are required.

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

Includes research reports, limited redacted run captures, original project code and the small historical helper ELF. No NVIDIA driver/MODS distributions, complete firmware/SPI dumps, credentials, or private correspondence. Bring your own matching inputs for offline parsers. Historical code is evidence, not a recommended experiment queue.

## Offline checks

Run `python3 tools/check_bundle.py` to verify hashes, embedded helper identity and local documentation links. [Recorded validation](validation/OFFLINE_VALIDATION.json) includes local-only SPI rebuild checks and owner-check fixtures. These checks are offline. The separate [two-CMP hot apply trial](validation/hardware_20261102/README.md) and [supplied VRAM runs](validation/vram_alias_20261102/REVIEW_RU.md) document runtime evidence and its limits.

## Research discussions

The link patch is above. The open questions are the fourth HBM stack and the live SM count, plus a full-capacity VRAM run. Original code contributions are welcome under MIT. See [CONTRIBUTING.md](CONTRIBUTING.md). Please include failed trials and restoration status as well as successful output.

Original project code and documentation are licensed under [MIT](LICENSE), copyright 2026 **6Robert123**. Historical archive and embedded-helper exclusions are described in [NOTICE.md](NOTICE.md).

Identifying fields in evidence copies are redacted ([data/provenance policy](docs/DATA_POLICY.md)).

## Support the project 🐕

If this project helped you, you can toss some Dogecoin my way:

`DJtYtCiA7Q3Us3nwrH8Sj8aVNpHBhUFDxH`
