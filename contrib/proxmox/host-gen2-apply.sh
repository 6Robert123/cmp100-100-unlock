#!/usr/bin/env bash
# On the Proxmox HOST, root. Apply the Gen2 recipe from the HOST, for guests where nothing can be installed
# (Windows VM): write the P104-style live recipe to the card's BAR0 (through the static `bar0-probe` binary),
# then retrain the upstream port twice (host-gen2-retrain.sh). EXPERIMENTAL (host hang / NMI risk accepted).
#
#   VMID=<vmid> ./host-gen2-apply.sh 0000:XX:00.0            # dry run: preflight + the plan, nothing written
#   VMID=<vmid> ./host-gen2-apply.sh 0000:XX:00.0 --apply
# Env: MIN_UPTIME (default 60 s: BAR0 is not touched earlier after the VM start), RETRIES (default 5),
#      PROBE (bar0-probe binary), RETRAIN (host-gen2-retrain.sh), FORCE=1 (skip the state check).
#
# Safety rules (host NMI on 2026-11-09 when BAR0 was polled across the vfio reset at VM start):
#  - refuse unless the VM is running for at least MIN_UPTIME s (guest firmware resets are over);
#  - the card state is checked with ONE read-only BAR0 snapshot, no polling;
#  - the recipe is applied only to the "driver finished init" state: the driver's final init rolls the recipe back.
#  - writes are the 7 values of the recipe; the card values are volatile (qm stop / qm start resets them).
set -euo pipefail
BDF=${1:?usage: VMID=<id> $0 CARD_BDF [--apply]}; APPLY=0; [ "${2:-}" = --apply ] && APPLY=1
VMID=${VMID:?set VMID of the running VM that holds the card}
case "$BDF" in *:*:*.*) ;; *) BDF="0000:$BDF" ;; esac
HERE=$(dirname "$(readlink -f "$0")")
PROBE=${PROBE:-$HERE/bar0-probe}; RETRAIN=${RETRAIN:-$HERE/host-gen2-retrain.sh}
MIN_UPTIME=${MIN_UPTIME:-60}; RETRIES=${RETRIES:-5}
LOG=${LOG:-/root/cmp100-gen2-apply-$(date +%Y%m%d-%H%M%S).log}
say() { echo "$@" | tee -a "$LOG"; }
die() { say "REFUSED: $*"; exit 1; }
RECIPE=(0x8872C=6 0x2241C=0x81 0x8841C=0xc0b40500 0x8C040=0x08049000 0x8C1C0=0x00020032 0x88610=1 0x880A8=2)

[ "$(id -u)" = 0 ] || die "need root"
[ -x "$PROBE" ] || die "no executable $PROBE (copy the static bar0-probe here)"
[ -x "$RETRAIN" ] || die "no executable $RETRAIN"
D=/sys/bus/pci/devices/$BDF
[ "$(cat "$D/vendor" 2>/dev/null)/$(cat "$D/device" 2>/dev/null)" = 0x10de/0x15c2 ] || die "$BDF is not 10de:15c2"
[ "$(basename "$(readlink "$D/driver" 2>/dev/null)" 2>/dev/null)" = vfio-pci ] || die "$BDF is not bound to vfio-pci"
qm status "$VMID" | grep -q running || die "VM $VMID is not running"
PIDF=/var/run/qemu-server/$VMID.pid
UP=$(ps -o etimes= -p "$(cat "$PIDF" 2>/dev/null || echo 0)" 2>/dev/null | tr -d ' ' || true)
[ -n "${UP:-}" ] || die "cannot read the uptime of VM $VMID ($PIDF)"
say "== $(date)  card $BDF, VM $VMID uptime ${UP}s (min $MIN_UPTIME s), kernel $(uname -r)"
[ "$UP" -ge "$MIN_UPTIME" ] || die "VM uptime ${UP}s < $MIN_UPTIME s: do not touch BAR0 this early after the VM start"

# One read-only BAR0 snapshot (no polling).
OUT=$("$PROBE" "$BDF"); echo "$OUT" >> "$LOG"
get() { echo "$OUT" | awk -v a="$1" '$1==a {print $NF; exit}'; }
LNKCAP=$(get 0x088084); FS4=$(get 0x02241c); CYA=$(get 0x08841c); LC0=$(get 0x08c040); RATE=$(get 0x08c1c0)
[ -n "$LNKCAP" ] && [ -n "$RATE" ] || die "cannot parse the bar0-probe snapshot (see $LOG)"
say "state: LnkCap=$LNKCAP 0x2241C=$FS4 CYA=$CYA 0x8C040=$LC0 0x8C1C0=$RATE"
# The width field 0x8C040[31:27] is kept as it is (x1 = 0x08.., x4 = 0x20..): the recipe only changes [19:18].
LC0_NEW=$(printf '0x%08x' $(( (LC0 & 0xF8000000) | 0x00049000 )))
RECIPE=(0x8872C=6 0x2241C=0x81 0x8841C=0xc0b40500 0x8C040=$LC0_NEW 0x8C1C0=0x00020032 0x88610=1 0x880A8=2)
SKIP_WRITES=0
if [ $(( LNKCAP & 0xf )) -ge 2 ]; then
  say "the card already advertises Gen2 (LnkCap max speed $(( LNKCAP & 0xf ))): the recipe is in place, only the retrain is needed"; SKIP_WRITES=1
elif [ "$FS4" = 0x00000081 ] && [ $(( (RATE >> 16) & 0xf )) -eq 3 ]; then
  [ "${FORCE:-0}" = 1 ] || die "pre-init state (0x2241C=0x81, 0x8C1C0[19:16]=3): the guest driver has not finished init; the recipe would be rolled back. Wait and retry."
elif [ "$FS4" = 0x00000000 ] && [ "$CYA" = 0xc0b46500 ] && [ $(( LC0 & 0x07ffffff )) -eq $(( 0x00089000 )) ] && [ $(( (RATE >> 16) & 0xf )) -eq 1 ]; then
  say "state OK: after driver init (Gen1 values), the recipe can be applied"
else
  [ "${FORCE:-0}" = 1 ] || die "unknown card state; the recipe values were computed for the after-init state (CYA 0xc0b46500, 0x8C040 0x?8089000 with any width in the top bits, 0x8C1C0[19:16]=1). Send $LOG and use FORCE=1 only on advice."
fi
say "plan: [$([ $SKIP_WRITES = 1 ] && echo skip || echo write)] recipe ${RECIPE[*]} (--keep); then RETRIES=$RETRIES TARGET=2 $RETRAIN $BDF --apply"
[ $APPLY = 1 ] || { say "DRY-RUN: nothing written. Use --apply."; exit 0; }

if [ $SKIP_WRITES = 0 ]; then
  W=$("$PROBE" "$BDF" "${RECIPE[@]}" --apply --keep); echo "$W" | tee -a "$LOG" | grep -E 'WRITE|PROBE_RESULT'
  [ "$(echo "$W" | grep -c ' STICKS')" -ge 6 ] || die "fewer than 6 of 7 writes stuck (0x8C1C0 may show CHANGED): see $LOG; not retraining"
  sleep 1
  HC=$(setpci -s "$BDF" CAP_EXP+0xc.l)
  [ $(( 0x$HC & 0xf )) -ge 2 ] || die "after the writes the host sees LnkCap max speed $(( 0x$HC & 0xf )) (rolled back?): not retraining"
  say "host sees LnkCap 0x$HC: the card advertises Gen2"
fi
logger -t cmp100-gen2 "VM $VMID: recipe applied, retraining"
set +e
R=$(RETRIES=$RETRIES TARGET=2 "$RETRAIN" "$BDF" --apply 2>&1)
set -e
echo "$R" | tee -a "$LOG" | grep -E 'attempt|RESULT|after retrain|LnkSta'
say "== final: $(lspci -vvv -s "$BDF" | grep -E 'LnkSta:' | tr -s ' ')"
# exit codes: 0 = Gen2 reached, 1 = refused (nothing written), 3 = recipe written but the link did not reach Gen2
echo "$R" | grep -q 'RESULT: link is at speed code' || exit 3
