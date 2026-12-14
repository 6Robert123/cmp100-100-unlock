#!/usr/bin/env bash
# On the Proxmox HOST, root. EXPERIMENTAL: force a FULL link retraining of a passthrough CMP (width renegotiation)
# by cycling Link Disable on its upstream port. A plain Retrain Link goes through Recovery and keeps the old width.
# Prerequisite: the card already advertises the wider link (0x8C040[31:27] raised with bar0-probe, see README.md).
# The card is NOT reset (no PERST); only the link goes down for CYCLE_MS and comes back.
#   VMID=<vmid> ./host-gen2-linkcycle.sh 0000:XX:00.0            # dry run: checks, prints the plan
#   VMID=<vmid> ./host-gen2-linkcycle.sh 0000:XX:00.0 --apply
# Env: VMID (required), CYCLE_MS (200), WIDTH_MIN (2), TARGET (2 = 5 GT/s; 1 before the guest driver init),
#      FORCE=1 (ignore the hot-plug refusal).
# The VM that holds the card MUST be paused (qm suspend <vmid>) - the script refuses otherwise. On an HP Gen8 host
# a link-down while the guest was running gave an uncorrectable error (Completion Timeout + Unexpected Completion),
# a firmware NMI (IOCK) and a card that lost its state (Windows showed 0 MB until qm stop / qm start). With the VM
# paused there were no errors. Change the width only BEFORE the guest driver loads: a Windows guest whose driver was
# already loaded rebooted after the width changed under it, even though the link was cycled while paused.
# If the port is hot-plug capable and pciehp is active the kernel would remove the device - the script REFUSES then.
set -euo pipefail
BDF=${1:?usage: $0 CARD_BDF [--apply]}; APPLY=0; [ "${2:-}" = --apply ] && APPLY=1
case "$BDF" in *:*:*.*) ;; *) BDF="0000:$BDF" ;; esac
CYCLE_MS=${CYCLE_MS:-200}; WIDTH_MIN=${WIDTH_MIN:-2}; TARGET=${TARGET:-2}
[ "$(id -u)" = 0 ] || { echo "need root"; exit 1; }
D=/sys/bus/pci/devices/$BDF
[ "$(cat "$D/vendor" 2>/dev/null)/$(cat "$D/device" 2>/dev/null)" = 0x10de/0x15c2 ] || { echo "$BDF is not 10de:15c2"; exit 1; }
VMID=${VMID:?set VMID of the VM that holds the card; it must be paused (qm suspend)}
qm status "$VMID" --verbose 2>/dev/null | grep -q '^qmpstatus: paused' \
  || { echo "REFUSED: VM $VMID is not paused. Run 'qm suspend $VMID' first: a link-down under a running guest can NMI the host."; exit 1; }
P=$(basename "$(dirname "$(readlink -f "$D")")")
LOG=/root/cmp100-gen2-linkcycle-$(date +%Y%m%d-%H%M%S).log
say() { echo "$@" | tee -a "$LOG"; }
rw() { setpci -s "$1" "$2" 2>/dev/null || echo 0; }
spd() { echo $(( 0x$1 & 0xf )); }
wid() { echo $(( (0x$1 >> 4) & 0x3f )); }
state() { local s; s=$(rw "$P" CAP_EXP+0x12.w); echo "speed=$(spd "$s") x$(wid "$s") training=$(( (0x$s >> 11) & 1 )) DLLLA=$(( (0x$s >> 13) & 1 ))"; }

say "== $(date) card $BDF, upstream port $P, kernel $(uname -r)"
CARD_CAP=$(rw "$BDF" CAP_EXP+0xc.l)
say "card LnkCap: max speed $(( 0x$CARD_CAP & 0xf )), max width x$(( (0x$CARD_CAP >> 4) & 0x3f ));  port: $(state);  port LnkCap 0x$(rw "$P" CAP_EXP+0xc.l)"
[ $(( (0x$CARD_CAP >> 4) & 0x3f )) -ge "$WIDTH_MIN" ] || { say "REFUSED: the card does not advertise width >= x$WIDTH_MIN (set 0x8C040[31:27] first)"; exit 1; }

FLAGS=$(rw "$P" CAP_EXP+0x2.w); SLOT_IMPL=$(( (0x$FLAGS >> 8) & 1 ))
SLTCAP=$(rw "$P" CAP_EXP+0x14.l); HP_CAP=$(( (0x$SLTCAP >> 6) & 1 )); SURPRISE=$(( (0x$SLTCAP >> 5) & 1 ))
PCIEHP=0; [ -d /sys/module/pciehp ] && PCIEHP=1
SLOTDIR=""; for sl in /sys/bus/pci/slots/*/address; do [ -e "$sl" ] || continue; case "$(cat "$sl")" in "${P%.*}"*) SLOTDIR=$(dirname "$sl");; esac; done
say "hot-plug check: slot_implemented=$SLOT_IMPL hotplug_capable=$HP_CAP surprise_removal=$SURPRISE pciehp_module_loaded=$PCIEHP kernel_slot=${SLOTDIR:-none}"
RISK=0; [ "$SLOT_IMPL" = 1 ] && [ "$HP_CAP" = 1 ] && [ "$PCIEHP" = 1 ] && RISK=1
if [ $RISK = 1 ] && [ "${FORCE:-0}" != 1 ]; then
  say "REFUSED: the port is hot-plug capable and pciehp is loaded: a link-down would be handled as a card removal. (FORCE=1 to override)"; exit 1
fi
[ $RISK = 1 ] && say "WARNING: hot-plug risk accepted by FORCE=1"
say "plan: TLS=$TARGET on the port, set Link Disable for ${CYCLE_MS} ms, clear it, wait up to 5 s for DLLLA, report speed/width; then restore the target speed."
[ $APPLY = 1 ] || { say "DRY-RUN: nothing written. Use --apply."; exit 0; }

ORIG_TLS=$(( 0x$(rw "$P" CAP_EXP+0x30.w) & 0xf ))
logger -t cmp100-gen2 "link cycle $P ($BDF): start"
setpci -s "$P" CAP_EXP+0x30.w="$(printf '0x%04x' "$TARGET")":0x000f
setpci -s "$P" CAP_EXP+0x10.w=0x0010:0x0010          # Link Disable = 1
sleep "$(awk -v m="$CYCLE_MS" 'BEGIN{printf "%.3f", m/1000}')"
setpci -s "$P" CAP_EXP+0x10.w=0x0000:0x0010          # Link Disable = 0
prev=""; up=0
for i in $(seq 250); do
  cur=$(state)
  if [ "$cur" != "$prev" ]; then say "  [sample $i] $cur"; prev=$cur; fi
  case "$cur" in *DLLLA=1*) up=$((up + 1));; *) up=0;; esac
  [ "$up" -ge 25 ] && break                           # link up and stable for ~25 samples
done
sleep 1
FINAL=$(rw "$P" CAP_EXP+0x12.w)
setpci -s "$P" CAP_EXP+0x30.w="$(printf '0x%04x' "$ORIG_TLS")":0x000f
logger -t cmp100-gen2 "link cycle $P ($BDF): done"
say "== final: $(state)"
say "== dmesg (aer/pcie/pciehp/vfio, last lines):"; dmesg | tail -n 60 | grep -iE 'aer|pcie|pciehp|nmi|vfio|link' | tail -n 12 | tee -a "$LOG" || true
if [ $(( (0x$FINAL >> 13) & 1 )) = 1 ] && [ "$(wid "$FINAL")" -ge "$WIDTH_MIN" ] && [ "$(spd "$FINAL")" -ge 1 ]; then
  say "RESULT: link is up at speed code $(spd "$FINAL") x$(wid "$FINAL")  (target speed code $TARGET; run host-gen2-retrain.sh if it is lower)"
else
  say "RESULT: width/link target not reached (speed code $(spd "$FINAL") x$(wid "$FINAL") DLLLA=$(( (0x$FINAL >> 13) & 1 ))); log $LOG"
fi
