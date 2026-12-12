#!/usr/bin/env bash
# Proxmox VE hookscript: arm the host-side CFG1 helper after the VM has started,
# so a passthrough CMP 100-100 comes up with 12 GB (no software inside the guest).
#
# Install:
#   install -D -m 0755 gp100_cfg1_race_host /usr/local/lib/cmp100/gp100_cfg1_race_host
#   install -m 0755 cmp100-hook.sh /var/lib/vz/snippets/cmp100-hook.sh
#   printf 'BDF=0000:XX:00.0\nHELPER_SHA=%s\n' "$(sha256sum /usr/local/lib/cmp100/gp100_cfg1_race_host | cut -d' ' -f1)" > /etc/default/cmp100
#   qm set <vmid> --hookscript local:snippets/cmp100-hook.sh
# PVE calls: cmp100-hook.sh <vmid> <phase>
#
# Safety rules (a host hung with an NMI when BAR0 was polled across the vfio reset at VM start):
#  - the helper NEVER runs while the VM is starting: in pre-start/pre-stop/post-stop any
#    instance for this VM is stopped before QEMU/vfio resets the card;
#  - it is started only in post-start (start-time resets are done) and stays quiet for $QUIET s;
#  - the hook always exits 0 so it can never block a VM start.
# A guest reboot from INSIDE the guest does not call the hook; the card resets and comes back
# with 6 GB (and Gen1 x1). Restart with qm stop / qm start instead.
#
# Optional PCIe link (EXPERIMENTAL, see README.md "PCIe Gen2 and link width"), in /etc/default/cmp100:
#   GEN2=1         after the helper, wait for the guest driver init, write the Gen2 recipe and retrain the
#                  upstream port (host-gen2-boot.sh -> host-gen2-apply.sh -> host-gen2-retrain.sh);
#   WIDTH_EARLY=1  (needs GEN2=1) before the guest runs: pause the VM, advertise a wider link, cycle the link,
#                  resume the VM; only then start the helper. Gave Gen2 x8 in an x8 slot.
#   WIDTH_FIELD=4  optional experimental width advertisement with WIDTH_EARLY=1; default is 16.
#   GEN2_DIR       where host-gen2-*.sh and bar0-probe are installed (default: the helper's directory).

CONF=${CMP100_CONF:-/etc/default/cmp100}
[ -r "$CONF" ] && . "$CONF"

BDF=${BDF:?set BDF in $CONF}
HELPER=${HELPER:-/usr/local/lib/cmp100/gp100_cfg1_race_host}
HELPER_SHA=${HELPER_SHA:-}      # sha256 of YOUR build of the helper; required
QUIET=${QUIET:-10}              # s; no BAR0 access while the guest firmware (OVMF) resets the card
TIMEOUT=${TIMEOUT:-120}         # s; keep it short: a long window can catch an in-guest reboot
TARGET=${TARGET:-0x02669000}
PERIOD_US=${PERIOD_US:-200}
GEN2=${GEN2:-0}
WIDTH_EARLY=${WIDTH_EARLY:-0}
WIDTH_FIELD=${WIDTH_FIELD:-16}
GEN2_DIR=${GEN2_DIR:-$(dirname "$HELPER")}

vmid=$1; phase=$2
unit=cmp100-helper-$vmid
unit_g2=cmp100-gen2-$vmid
log() { logger -t cmp100-hook "VM $vmid $phase: $*"; }

# Stop a transient unit and log the real outcome: after the NMI incident the journal must show
# whether the helper was really gone before QEMU/vfio reset the card.
stop_unit() {
  local u=$1 what=$2 out rc
  if systemctl is-active -q "$u" 2>/dev/null; then
    out=$(systemctl stop "$u" 2>&1); rc=$?
    if [ "$rc" -eq 0 ] && ! systemctl is-active -q "$u" 2>/dev/null; then
      log "$what stopped"
    else
      log "ERROR: $what NOT stopped (systemctl stop $u rc=$rc${out:+: $out}; state now: $(systemctl is-active "$u" 2>&1))"
    fi
  fi
  systemctl reset-failed "$u" 2>/dev/null
}
stop_helper() { stop_unit "$unit" helper; }
stop_gen2() { stop_unit "$unit_g2" "gen2 unit"; }

case "$phase" in
pre-start|post-stop|pre-stop)
  stop_gen2; stop_helper ;;
post-start)
  stop_gen2; stop_helper
  if [ -z "$HELPER_SHA" ] || [ ! -x "$HELPER" ] \
     || [ "$(sha256sum "$HELPER" | cut -d' ' -f1)" != "$HELPER_SHA" ]; then
    log "helper missing or SHA256 mismatch (set HELPER_SHA in $CONF) - not starting"; exit 0
  fi
  D=/sys/bus/pci/devices/$BDF
  if [ "$(cat "$D/vendor" 2>/dev/null)/$(cat "$D/device" 2>/dev/null)" != 0x10de/0x15c2 ] \
     || [ "$(basename "$(readlink "$D/driver" 2>/dev/null)" 2>/dev/null)" != vfio-pci ]; then
    log "$BDF is not a CMP 10de:15c2 bound to vfio-pci - not starting"; exit 0
  fi
  if [ "$WIDTH_EARLY" = 1 ]; then
    case "$WIDTH_FIELD" in
      4|16) ;;
      *) log "unsupported WIDTH_FIELD=$WIDTH_FIELD; early width step skipped (use 4 or 16)"; WIDTH_EARLY=0 ;;
    esac
  fi
  if [ "$GEN2" = 1 ] && [ "$WIDTH_EARLY" = 1 ] && [ -x "$GEN2_DIR/host-gen2-boot.sh" ]; then
    # Early mode: the gen2 unit pauses the VM, widens the link, resumes the VM and only THEN starts the
    # helper (its quiet window must match the guest boot), then applies Gen2 after the driver init.
    if systemd-run --unit="$unit_g2" --collect --quiet -E VMID="$vmid" -E BDF="$BDF" -E HELPER_UNIT="$unit" -E EARLY=1 \
         -E WIDTH_FIELD="$WIDTH_FIELD" \
         -E HELPER="$HELPER" -E HELPER_TARGET="$TARGET" -E HELPER_TIMEOUT="$TIMEOUT" -E HELPER_QUIET="$QUIET" \
         -E HELPER_PERIOD_US="$PERIOD_US" "$GEN2_DIR/host-gen2-boot.sh"; then
      log "gen2 unit started (early width mode): it starts the helper after resuming the VM"
      exit 0
    fi
    log "failed to start the gen2 unit (early width mode) - starting the helper the normal way"
  fi
  # Separate transient unit: does not block qm start; log: journalctl -u $unit
  systemd-run --unit="$unit" --collect --quiet \
    "$HELPER" "$BDF" "$TARGET" "$TIMEOUT" --wait-reset --quiet "$QUIET" --period-us "$PERIOD_US" \
    && log "helper started (quiet ${QUIET}s, timeout ${TIMEOUT}s)" \
    || log "failed to start helper"
  # Gen2: a separate unit waits for the helper and the guest driver init, then writes the recipe and retrains.
  if [ "$GEN2" = 1 ] && [ -x "$GEN2_DIR/host-gen2-boot.sh" ]; then
    systemd-run --unit="$unit_g2" --collect --quiet -E VMID="$vmid" -E BDF="$BDF" -E HELPER_UNIT="$unit" \
      "$GEN2_DIR/host-gen2-boot.sh" \
      && log "gen2 unit started" || log "failed to start the gen2 unit"
  fi
  ;;
esac
exit 0
