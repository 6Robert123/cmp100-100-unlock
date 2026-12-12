# CMP 100-100 · Native PCIe Gen2 ×16 and 12 GiB observation

The supported install is the [patch](../README.md). It applies 12 GiB, Gen2, and width on the next boot, only to the CMP 100-100 cards you choose.

On the soldered card, both endpoint and upstream `LnkSta` read `5.0 GT/s ×16`, the copy test reported 5669.1/6107.1 MiB/s H2D/D2H, and `PASS_QUICK` covered 11,264 MiB. NVML reported 12,288 MiB. This is the tested board and that memory range, not a full 12 GiB test.

**x16 needs the coupling capacitors.** The ×16 result was measured after those capacitors were fitted on the tested board. The photo is on the main page. An unsoldered board trains only as wide as the populated lanes, usually ×1. There is no Gen2 ×16 measurement here on a board with empty pads.

**nvidia-smi can show Gen 1 while the link is Gen 2.** In one native run, `nvidia-smi` reported Gen 1 while both `LnkSta` ends read `5.0 GT/s ×16`, and the copy test moved data on that link. The driver had sampled the link before the Gen2 retrain. The patch binds the driver again without a reset, and after that reread `nvidia-smi` can show generation 2. Generation and lane width are separate fields. An idle card can also drop its current speed. If the numbers disagree, read both `LnkSta` ends in the same boot, at idle and during a copy. [NVIDIA SMI documentation](https://docs.nvidia.com/deploy/nvidia-smi/index.html#gpu-link-information)

An earlier screenshot of three cards at 12,288 MiB mixed generations and widths, including one row read as Gen2 ×4. That frame is not the selective patch result. Unselected cards are not patched. An unsoldered card stays at its populated width.

The fourth HBM stack is still off. The live SM count on this configuration has not been measured again. An older check counted 48 SMs on one card. Those two questions are the next work.

Special thanks to **NotebookKiller** for the Proxmox/VFIO Gen2 ×8 result and for writing down the failed cases and the limits. Thanks to everyone who tested boards and sent logs.
