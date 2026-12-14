#!/usr/bin/env bash
# On the Proxmox HOST, root. Retrain the PHYSICAL link of a passthrough CMP 100-100 to Gen2 (5 GT/s).
# EXPERIMENTAL, can cause a PCIe fatal error -> firmware-first NMI -> host hang (accepted risk).
#
# Prerequisite: the card must already ADVERTISE Gen2, i.e. the P104-style recipe was written after the guest
# driver init and KEPT (host-gen2-apply.sh does that and then calls this script).
# This script checks that the card's LnkCap (as seen from the host) shows max speed >= TARGET (default 2 = 5 GT/s;
# TARGET=3 = 8 GT/s), then sets the target link speed of the upstream port to TARGET and sets Retrain Link. It never touches BAR0.
#   ./host-gen2-retrain.sh 0000:XX:00.0            # dry run: only reads and prints the plan
#   ./host-gen2-retrain.sh 0000:XX:00.0 --apply
# Afterwards the target speed of the port is restored (the link itself is not retrained back).
# If the link does not come back: qm stop <vmid>; if needed reboot the host (the card mirror regs are volatile).
set -euo pipefail
WIDTH_MIN=${WIDTH_MIN:-1}   # success also needs link width >= WIDTH_MIN (e.g. 2+ for the width experiment)
TARGET=${TARGET:-2}   # target link speed code: 2 = 5 GT/s (Gen2), 3 = 8 GT/s (Gen3)
BDF=${1:?usage: [TARGET=2|3] $0 CARD_BDF [--apply]}; APPLY=0; [ "${2:-}" = --apply ] && APPLY=1
case "$BDF" in *:*:*.*) ;; *) BDF="0000:$BDF" ;; esac
[ "$(id -u)" = 0 ] || { echo "need root"; exit 1; }
D=/sys/bus/pci/devices/$BDF
[ -e "$D" ] || { echo "no device $BDF"; exit 1; }
[ "$(cat "$D/vendor")/$(cat "$D/device")" = 0x10de/0x15c2 ] || { echo "$BDF is not 10de:15c2"; exit 1; }
P=$(basename "$(dirname "$(readlink -f "$D")")")
[ -e "/sys/bus/pci/devices/$P" ] || { echo "cannot find the upstream port of $BDF"; exit 1; }
LOG=/root/cmp100-gen2-$(date +%Y%m%d-%H%M%S).log
say() { echo "$@" | tee -a "$LOG"; }
rw() { setpci -s "$1" "$2" 2>/dev/null || echo 0; }          # prints hex
spd() { echo $(( 0x$1 & 0xf )); }
wid() { echo $(( (0x$1 >> 4) & 0x3f )); }

show() {
  local sta; sta=$(rw "$P" CAP_EXP+0x12.w)
  say "  port $P: LnkSta speed code $(spd "$sta") width x$(wid "$sta") training=$(( (0x$sta >> 11) & 1 )) DLLLA=$(( (0x$sta >> 13) & 1 ))  LnkCtl2 TLS=$(( 0x$(rw "$P" CAP_EXP+0x30.w) & 0xf ))"
  say "  card $BDF: LnkCap max speed code $(( 0x$(rw "$BDF" CAP_EXP+0xc.l) & 0xf )), LnkCap2 0x$(rw "$BDF" CAP_EXP+0x2c.l)"
}
say "== $(date)  card $BDF, upstream port $P, kernel $(uname -r)"
show
PORT_CAP2=$(rw "$P" CAP_EXP+0x2c.l); CARD_SPD=$(( 0x$(rw "$BDF" CAP_EXP+0xc.l) & 0xf ))
[ $(( (0x$PORT_CAP2 >> TARGET) & 1 )) = 1 ] || { say "REFUSED: upstream port $P does not support speed code $TARGET (LnkCap2 0x$PORT_CAP2)"; exit 1; }
[ "$CARD_SPD" -ge "$TARGET" ] || { say "REFUSED: the card does not advertise speed code $TARGET (LnkCap max speed code $CARD_SPD). Apply the recipe first (host-gen2-apply.sh)."; exit 1; }
ORIG_TLS=$(( 0x$(rw "$P" CAP_EXP+0x30.w) & 0xf ))
say "plan: port TLS $ORIG_TLS -> $TARGET, set Retrain Link, wait up to 3 s, report, restore TLS=$ORIG_TLS"
[ $APPLY = 1 ] || { say "DRY-RUN: nothing written. Use --apply."; exit 0; }
logger -t cmp100-gen2 "retrain $P ($BDF) to Gen2: start"
RETRIES=${RETRIES:-1}      # env RETRIES=N: repeat the retrain up to N times until the link runs at >= 5 GT/s
ATTEMPTS=0
for att in $(seq "$RETRIES"); do
  ATTEMPTS=$att
  say "-- attempt $att/$RETRIES"
  setpci -s "$P" CAP_EXP+0x30.w="$(printf '0x%04x' "$TARGET")":0x000f
  setpci -s "$P" CAP_EXP+0x10.w=0x0020:0x0020
  # Fast trace: sample the port's LnkSta back to back (~1-2 ms per setpci) and log every change, so a short
  # retrain (or a drop to Recovery/Detect and back) is not missed. ~200 samples.
  prev=""
  for i in $(seq 200); do
    sta=$(rw "$P" CAP_EXP+0x12.w)
    cur="speed=$(spd "$sta") x$(wid "$sta") training=$(( (0x$sta >> 11) & 1 )) DLLLA=$(( (0x$sta >> 13) & 1 ))"
    if [ "$cur" != "$prev" ]; then say "  [sample $i] $cur"; prev=$cur; fi
  done
  sta=$(rw "$P" CAP_EXP+0x12.w)
  if [ "$(spd "$sta")" -ge "$TARGET" ] && [ "$(wid "$sta")" -ge "$WIDTH_MIN" ]; then say "attempt $att: link at speed code $(spd "$sta") x$(wid "$sta")"; break; fi
  say "attempt $att: still speed code $(spd "$sta") x$(wid "$sta")"
  sleep 1
done
say "attempts used: $ATTEMPTS"
say "== after retrain:"
show
setpci -s "$P" CAP_EXP+0x30.w="$(printf '0x%04x' "$ORIG_TLS")":0x000f
logger -t cmp100-gen2 "retrain $P ($BDF) to Gen2: done"
say "== dmesg (aer/pcie, last lines):"; dmesg | tail -n 40 | grep -iE 'aer|pcie|nmi|vfio' | tail -n 10 | tee -a "$LOG" || true
NOW=$(( 0x$(rw "$P" CAP_EXP+0x12.w) & 0xf ))
STA=$(rw "$P" CAP_EXP+0x12.w)
if [ "$NOW" -ge "$TARGET" ] && [ "$(wid "$STA")" -ge "$WIDTH_MIN" ] && [ $(( (0x$STA >> 13) & 1 )) = 1 ]; then say "RESULT: link is at speed code $NOW x$(wid "$STA")"; else say "RESULT: target not reached or link down (speed code $NOW x$(wid "$STA"), want >= $TARGET x$WIDTH_MIN); log $LOG"; fi
