# CMP 100-100 · Native PCIe Gen2 ×16 and 12 GiB observation

A December 2026 Linux screenshot on NVIDIA `580.196.07` shows three CMP 100-100 devices reporting 12,288 MiB each. Their current links were Gen2 ×4, Gen2 ×16 and Gen1 ×1. The public table uses anonymous labels. The correspondence between the screenshot and the separate native test still needs a same-boot record.

In a separate native test report, the owner recorded `5.0 GT/s ×16` in both endpoint and upstream `LnkSta`, 5669.1/6107.1 MiB/s H2D/D2H, and `PASS_QUICK` over 11,264 MiB. The result is scoped to the tested setup and memory range. The exact build archive still needs a launch receipt tying its SHA-256 to the measured boot.

**Hardware condition for the observed Gen2 ×16 result.** The owner fitted PCIe AC-coupling capacitors on all lanes of the tested board. The ×16 result was observed after this board modification. The owner reports having photographed the modification. This experiment provides no Gen2 ×16 measurement on an unmodified board.

**Observed discrepancy.** In one native run, `nvidia-smi` reported Gen1 while endpoint and upstream `lspci LnkSta` both read `5.0 GT/s ×16`. Those paired readings indicate negotiated Gen2 ×16 at the time of measurement, and the H2D/D2H test confirmed data transfer on that link.

PCIe generation and lane width are separate fields. NVIDIA documents that current link metrics can drop while the GPU is idle. If your readings disagree, capture endpoint and upstream `LnkSta` in the same boot, both at idle and during a host/device transfer. [NVIDIA SMI documentation](https://docs.nvidia.com/deploy/nvidia-smi/index.html#gpu-link-information)

Next measurements include the active SM count on the current setup, repeatability across boots, and the relationship between logical FBPA groups and the physical fourth HBM stack.

Special thanks to **NotebookKiller** for the independently reported Proxmox/VFIO Gen2 ×8 result and for documenting the failed cases and test limits. Thanks to everyone who helped with hardware, testing and analysis. The owner assembled the combined build with assistance from Grok.
