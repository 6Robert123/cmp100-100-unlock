# Roadmap and ideas

Things worth doing next. None of this is promised, it's just a list. If the topic already has an open issue, post there; if not, open a new one. Help is very welcome.

## Good places to jump in

- **NVML vs driver version mismatch ([#9](https://github.com/6Robert123/cmp100-100-unlock/issues/9)).** Tell apart the case where the NVML library version doesn't match the loaded NVIDIA kernel module from a patch failure, without hiding a failed check.
- **Compatibility table.** Which cards, boards and slots were tested, and the observed results. Runs in electrically x1 and x4 slots are especially wanted. Reports need both widths: the slot's and the actual link's.
- **Proxmox helper.** Polish `contrib/proxmox` from PR [#3](https://github.com/6Robert123/cmp100-100-unlock/pull/3) and [#6](https://github.com/6Robert123/cmp100-100-unlock/pull/6).
- **llama.cpp benchmarks.** tok/s on one card and on several.
- **Multi-model orchestration (separate experiment).** One model per card. A different test from scaling a single model.

## Research

- **FBPA and HBM stacks.** Figure out how logical FBPA groups map to physical stacks. More than 12 GiB is not confirmed and not promised.
- **Active SMs.** Count how many SMs actually work on different revisions.
- **Repeatability.** Check that results hold across reboots and different boards.
