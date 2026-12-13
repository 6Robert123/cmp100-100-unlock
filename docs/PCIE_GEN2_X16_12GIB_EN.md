# CMP 100-100 · Native PCIe Gen2 ×16 and 12 GiB observation

The supported install is the [patch](../README.md). It applies 12 GiB and Gen2 on the next boot, only to the CMP 100-100 cards you choose. The link keeps the width it already trained. `--width` is the separate step that tries to train more lanes.

On the soldered card, both endpoint and upstream `LnkSta` read `5.0 GT/s ×16`, the copy test reported 5669.1/6107.1 MiB/s H2D/D2H, and `PASS_QUICK` covered 11,264 MiB. NVML reported 12,288 MiB. This is the tested board and that memory range, not a full 12 GiB test.

**Width: soldered card vs stock card.** On a card with the lane coupling capacitors soldered, width works: it runs at x16 in every x16 slot tried and at x8 in an x8 slot (x4 slots not tried), and the x16 result above was measured on it (photo on the main page). On a stock card with empty pads width can be a problem: only lanes with capacitors can train, and with the width patch it sometimes does not work, sometimes gives x1, sometimes x4. In x8 and x4 slots `--width` stops before the width write (BAR0 reads `0xffffffff`, cause unknown). Without `--width` a soldered card in an x8 slot runs as x8.

**nvidia-smi can show Gen 1 while the link is Gen 2.** In one native run, `nvidia-smi` reported Gen 1 while both `LnkSta` ends read `5.0 GT/s ×16`, and the copy test moved data on that link. The driver had sampled the link before the Gen2 retrain. In the published run, `nvidia-smi` still showed generation 1, so the measured speed comes from `lspci` `LnkSta` on both ends. Generation and lane width are separate fields. An idle card can also drop its current speed. If the numbers disagree, read both `LnkSta` ends in the same boot, at idle and during a copy. [NVIDIA SMI documentation](https://docs.nvidia.com/deploy/nvidia-smi/index.html#gpu-link-information)

An earlier screenshot of three cards at 12,288 MiB mixed generations and widths, including one row read as Gen2 ×4. That frame is not the selective patch result. Unselected cards are not patched. 

The fourth HBM stack is still off. The live SM count on this configuration has not been measured again. An older check counted 48 SMs on one card. Those two questions are the next work.

## Built together 🙌

Gen2 and x16 on the CMP 100-100 are a community effort. This patch wouldn't exist without the people in the issues and PRs. Huge thanks to:

- [@NotebookKiller](https://github.com/NotebookKiller) mapped the link width register `0x8C040[31:27]` and showed that full link training has to happen before the driver loads. Got Gen2 x8 together with 12 GiB in a Proxmox VM: [issue #5](https://github.com/6Robert123/cmp100-100-unlock/issues/5), [PR #3](https://github.com/6Robert123/cmp100-100-unlock/pull/3), [PR #6](https://github.com/6Robert123/cmp100-100-unlock/pull/6). The native patch is built on that work.
- [@Anton559285](https://github.com/Anton559285) shared Gen2 patch files and test results on CMP 100-100, P104 and P102: [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1).
- [@Boring-Klaus](https://github.com/Boring-Klaus) opened [issue #1](https://github.com/6Robert123/cmp100-100-unlock/issues/1) about x16 and shared VBIOS and GPU-Z data.
- [@efwfwfewa151](https://github.com/efwfwfewa151) pointed us to xrip's [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock) and raised the capacitor questions.
- [@nimbler](https://github.com/nimbler) independently replicated 12 GiB: [issue #4](https://github.com/6Robert123/cmp100-100-unlock/issues/4).
- [@xrip](https://github.com/xrip) wrote [cmp50hx-unlock](https://github.com/xrip/cmp50hx-unlock), which inspired ideas here.

And thanks to everyone who tested boards, sent logs, and kept asking about this card!
