#!/bin/sh
# Slice 3 microVM host-proof harness — run ON the Z690 as muse_agent.
# Disposable dirs only; does not touch Docker/LastBook/Dexter/Qwen.
# Prerequisites (exact blockers if absent, reported not worked around):
#   1. /dev/kvm openable rw by muse_agent (kvm group membership is a
#      Jay/host-admin change; this script never changes groups).
#   2. firecracker binary (host-installed; no download performed here).
#   3. guest kernel + rootfs image containing /opt/fleet/guest-init
#      (guest/guest-init.sh) and python3; rootfs sha256 pinned.
# Usage: FC=/path/firecracker KERNEL=/path/vmlinux ROOTFS=/path/rootfs.ext4 \
#        ROOTFS_SHA256=<hex> sh z690-proof.sh
set -eu
echo "== identity =="; id
echo "== kvm =="; ls -l /dev/kvm || { echo "BLOCKER: no /dev/kvm"; exit 2; }
if [ -r /dev/kvm ] && [ -w /dev/kvm ]; then echo "kvm: openable rw"; else
  echo "BLOCKER: /dev/kvm not openable rw by $(id -un) (group change needs Jay/host admin)"; exit 2; fi
for v in FC KERNEL ROOTFS ROOTFS_SHA256; do
  eval "val=\${$v:-}"; [ -n "$val" ] || { echo "BLOCKER: $v unset"; exit 2; }
done
[ -x "$FC" ] || { echo "BLOCKER: firecracker not executable: $FC"; exit 2; }
echo "== rootfs digest =="
actual=$(sha256sum "$ROOTFS" | awk '{print $1}')
[ "$actual" = "$ROOTFS_SHA256" ] || { echo "BLOCKER: rootfs digest mismatch"; exit 2; }
WORK=$(mktemp -d /tmp/microvm-proof.XXXXXX); trap 'rm -rf "$WORK"' EXIT
mkdir -p "$WORK/snapshot"; echo "proof" > "$WORK/snapshot/README"
# Snapshot drive must be a filesystem image for Firecracker; caller
# provides SNAPSHOT_IMG (ext4) — a bare directory is refused by design
# in the adapter until image staging lands (see RECEIPT residuals).
[ -n "${SNAPSHOT_IMG:-}" ] && [ -f "$SNAPSHOT_IMG" ] || {
  echo "BLOCKER: SNAPSHOT_IMG (ext4 image) unset/absent"; exit 2; }
cat > "$WORK/fc.json" <<EOF
{"boot-source":{"kernel_image_path":"$KERNEL","boot_args":"console=ttyS0 reboot=k panic=1 pci=off init=/opt/fleet/guest-init fleet_argv_b64=$(printf '["/bin/echo","fleet-microvm-ok"]' | base64 -w0) fleet_tenant=proof fleet_nonce=proofnonce fleet_snapshot_digest=sha256:proof fleet_pids=64 fleet_cpu_ms=10000 fleet_out_max=65536"},
 "drives":[{"drive_id":"rootfs","path_on_host":"$ROOTFS","is_root_device":true,"is_read_only":true},
           {"drive_id":"snapshot","path_on_host":"$SNAPSHOT_IMG","is_root_device":false,"is_read_only":true}],
 "machine-config":{"vcpu_count":1,"mem_size_mib":256,"smt":false},
 "network-interfaces":[]}
EOF
echo "== boot (30s deadline) =="
timeout 30 "$FC" --api-sock "$WORK/api.sock" --config-file "$WORK/fc.json" > "$WORK/serial.log" 2>&1 || true
# Guest contract after Opus R1 (see guest/guest-init.sh): exactly one
# result marker, stdout base64-encoded, check run as uid 65534 with the
# console locked. This harness does NOT stage/verify digests the way the
# adapter does; it only proves the guest side boots and reports.
n=$(grep -a -o "FLEET_RESULT " "$WORK/serial.log" | wc -l)
[ "$n" -eq 1 ] || { echo "FAIL: expected exactly 1 FLEET_RESULT marker, saw $n"; tail -20 "$WORK/serial.log"; exit 1; }
grep -a "^FLEET_RESULT " "$WORK/serial.log" | grep -q '"stdout_b64":"ZmxlZXQtbWljcm92bS1vawo="' || {
  echo "FAIL: guest stdout is not fleet-microvm-ok"; exit 1; }
grep -a "^FLEET_RESULT " "$WORK/serial.log" | grep -q '"uid":65534,"console_locked":true' || {
  echo "FAIL: check did not run privilege-separated (uid 65534, console locked)"; exit 1; }
echo "PROOF PASS: guest ran argv as uid 65534, console locked, one result line, no NIC configured"
echo "NOT COVERED HERE: forged-result attempt from inside the check, escape matrix, cross-tenant fixture."
