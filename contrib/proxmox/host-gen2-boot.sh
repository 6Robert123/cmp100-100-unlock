#!/usr/bin/env bash
# Transient systemd unit started by cmp100-hook.sh in post-start. Always exits 0.
#
# EARLY=1 (hook option WIDTH_EARLY=1): FIRST, before the guest runs its firmware/driver:
#   pause the VM (qm suspend), wait until vfio's host-driven resets are over, check the card is in the pre-init state,
#   advertise the wide link from the card (0x8C040[31:27]) and cycle Link Disable on the upstream port (full retraining:
#   Gen1 x8 on our x8 slot), resume the VM, and only THEN start the CFG1 helper (its quiet window must match the guest boot).
#   Changing the link under a loaded Windows driver crashed Windows; before the driver loads it is harmless.
# Then (always): wait for the helper unit to finish, retry host-gen2-apply.sh until the guest driver has finished its init
#   and the Gen2 recipe + retrain went through, or GEN2_DEADLINE seconds pass.
# Env from the hook: VMID, BDF, HELPER_UNIT. EARLY=1 also: HELPER, HELPER_TARGET, HELPER_TIMEOUT, HELPER_QUIET,
#   HELPER_PERIOD_US.
# Optional: GEN2_DEADLINE (420), GEN2_POLL (10), WIDTH_FIELD (16; set 4 for the experimental VM x4 path),
#   MIN_WAIT (9) and MAX_WAIT (20): seconds to let vfio settle before touching BAR0.
# The VM is ALWAYS resumed (trap). If it ever stays paused: qm resume <vmid>.
# Log: journalctl -u cmp100-gen2-<vmid>; details /root/cmp100-gen2-boot-<vmid>.log
set -u
VMID=${VMID:?}; BDF=${BDF:?}; HELPER_UNIT=${HELPER_UNIT:-cmp100-helper-$VMID}
DIR=$(dirname "$(readlink -f "$0")")
DEADLINE=${GEN2_DEADLINE:-420}; POLL=${GEN2_POLL:-10}
WIDTH_FIELD=${WIDTH_FIELD:-16}; MIN_WAIT=${MIN_WAIT:-9}; MAX_WAIT=${MAX_WAIT:-20}
export LOG=${LOG:-/root/cmp100-gen2-boot-$VMID.log}
log() { logger -t cmp100-gen2 "VM $VMID: $*"; echo "$(date +%T) $*"; }
t0=$SECONDS; PAUSED=0; EVER_PAUSED=0; RUN_S=0

is_paused() { qm status "$VMID" --verbose 2>/dev/null | grep -q '^qmpstatus: paused'; }
resume_vm() {
  [ "$PAUSED" = 1 ] || return 0
  if qm resume "$VMID" >/dev/null 2>&1; then log "VM resumed"; else log "WARNING: qm resume failed: run 'qm resume $VMID'"; fi
  PAUSED=0
}
trap resume_vm EXIT INT TERM

hda_count() { dmesg 2>/dev/null | grep -c "vfio-pci $BDF: Enabling HDA controller"; }
get() { echo "$1" | awk -v a="$2" '$1==a {print $NF; exit}'; }

early_step() {
  local i out lc fs lc0 new w c cur last tlast
  case "$WIDTH_FIELD" in
    4|16) ;;
    *) log "early: unsupported WIDTH_FIELD=$WIDTH_FIELD (expected 4 or 16): step skipped"; return 1 ;;
  esac
  for i in 1 2 3 4 5 6 7 8 9 10; do
    if qm suspend "$VMID" >/dev/null 2>&1; then PAUSED=1; EVER_PAUSED=1; break; fi
    sleep 1
  done
  [ "$PAUSED" = 1 ] || { RUN_S=$((SECONDS - t0)); log "early: cannot pause the VM: step skipped"; return 1; }
  RUN_S=$((SECONDS - t0))
  is_paused || { log "early: qm suspend succeeded but the VM is not paused: step skipped"; return 1; }
  log "early: VM paused (guest ran ~${RUN_S}s)"
  # let the host-driven vfio resets (second 'Enabling HDA controller', ~7 s after the start) finish before touching BAR0
  last=$(hda_count); tlast=$SECONDS
  while :; do
    cur=$(hda_count); [ "$cur" != "$last" ] && { last=$cur; tlast=$SECONDS; }
    [ $((SECONDS - t0)) -ge "$MIN_WAIT" ] && [ $((SECONDS - tlast)) -ge 3 ] && break
    [ $((SECONDS - t0)) -ge "$MAX_WAIT" ] && break
    sleep 1
  done
  is_paused || { log "early: the VM is no longer paused: step skipped"; return 1; }
  out=$("$DIR/bar0-probe" "$BDF" 2>&1); echo "$out" >> "$LOG"
  lc=$(get "$out" 0x088084); fs=$(get "$out" 0x02241c); lc0=$(get "$out" 0x08c040)
  [ -n "$lc" ] && [ -n "$lc0" ] || { log "early: cannot read the card ($(echo "$out" | head -1)): step skipped"; return 1; }
  if [ $(( lc & 0xf )) -ne 1 ] || [ "$fs" != 0x00000081 ] || [ $(( lc0 & 0x07ffffff )) -ne $(( 0x00009000 )) ]; then
    log "early: the card is not in the pre-init state (LnkCap=$lc 0x2241C=$fs 0x8C040=$lc0): step skipped"; return 1
  fi
  new=$(printf '0x%08x' $(( (lc0 & 0x07ffffff) | (WIDTH_FIELD << 27) )))
  w=$("$DIR/bar0-probe" "$BDF" 0x8C040=$new --apply --keep 2>&1); echo "$w" >> "$LOG"
  echo "$w" | grep -q ' STICKS' || { log "early: the width write did not stick: step skipped"; return 1; }
  log "early: width advertised (0x8C040=$new, x$WIDTH_FIELD)"
  c=$(TARGET=1 WIDTH_MIN=1 "$DIR/host-gen2-linkcycle.sh" "$BDF" --apply 2>&1); echo "$c" >> "$LOG"
  log "early: $(echo "$c" | grep -E 'RESULT|REFUSED' | tail -1)"
  echo "$c" | grep -q 'RESULT: link is up' || return 1
  return 0
}

start_helper() {   # quiet window shortened by the time the guest has already been running
  local q=$(( ${HELPER_QUIET:-10} - RUN_S - 1 )); [ "$q" -lt 0 ] && q=0
  systemd-run --unit="$HELPER_UNIT" --collect --quiet "$HELPER" "$BDF" "$HELPER_TARGET" "$HELPER_TIMEOUT" \
    --wait-reset --quiet "$q" --period-us "${HELPER_PERIOD_US:-200}" \
    && log "helper started (quiet ${q}s)" || log "could not start the helper"
}

if [ "${EARLY:-0}" = 1 ]; then
  early_step || log "early step failed or skipped: continuing with the normal boot sequence"
  resume_vm
  [ "$EVER_PAUSED" = 0 ] && RUN_S=$((SECONDS - t0))   # never paused: the guest ran all this time
  start_helper
fi

OUT=""
while systemctl is-active -q "$HELPER_UNIT" 2>/dev/null; do
  [ $((SECONDS - t0)) -lt "$DEADLINE" ] || { log "helper still running after ${DEADLINE}s: giving up"; exit 0; }
  sleep 2
done
log "helper finished; waiting for the guest driver init"
while [ $((SECONDS - t0)) -lt "$DEADLINE" ]; do
  OUT=$(VMID=$VMID "$DIR/host-gen2-apply.sh" "$BDF" --apply 2>&1); rc=$?
  case $rc in
    0) log "Gen2 applied: $(echo "$OUT" | grep -E 'final|RESULT' | tail -2 | tr '\n' ' ')"; exit 0 ;;
    3) log "recipe written but the link did not reach Gen2 (see $LOG)"; exit 0 ;;
  esac
  sleep "$POLL"
done
log "gave up after ${DEADLINE}s: card state not ready (last: $(echo "$OUT" | grep -m1 REFUSED | tail -1))"
exit 0
