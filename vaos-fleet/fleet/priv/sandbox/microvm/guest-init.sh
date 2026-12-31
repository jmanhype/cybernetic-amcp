#!/bin/sh
# Fleet microVM guest init — runs as root, PID 1, inside the Firecracker guest.
#
# Contract with Cybernetic.Sandbox.MicroVM.FirecrackerLauncher
# ------------------------------------------------------------
# kernel cmdline:
#   fleet_argv_b64=<base64 of the canonical JSON argv>
#   fleet_tenant=<id> fleet_nonce=<hex> fleet_snapshot_digest=sha256:<hex>
#   fleet_pids=<n> fleet_cpu_ms=<n> fleet_out_max=<bytes>
# snapshot drive: /dev/vdb mounted read-only,nosuid,nodev at /snapshot
# output: EXACTLY ONE line  FLEET_RESULT <json>  on the serial console,
#         then poweroff. The host refuses a run with zero or >1 markers.
#
# Authentication boundary (read this before changing anything)
# ------------------------------------------------------------
# The nonce is NOT a secret: every guest process can read /proc/cmdline.
# The result line is trusted only because customer code cannot write to
# the serial console. That rests on, all of which this script sets up:
#   * the check runs as uid/gid 65534, no supplementary groups, in its
#     own session with no controlling tty, stdin </dev/null, stdout and
#     stderr on pipes read by root;
#   * /dev/ttyS0, /dev/console and every other console/kmsg node are
#     root:root 0600 BEFORE the check starts, and that is verified;
#   * the snapshot is mounted nosuid,nodev and no_new_privs is set when
#     the kernel supports it, so a setuid binary in customer content
#     cannot regain root;
#   * console loglevel is lowered so kernel messages provoked by the
#     check do not reach the serial line.
# It holds only as far as the pinned kernel and pinned rootfs enforce
# it; the host verifies both digests on every run. A guest-kernel
# privilege escalation defeats it. If the lockdown or the privilege
# drop cannot be established the check is NOT run.
#
# Requires python3 in the rootfs. The root-side python runs with -I and
# from /, never from the snapshot, so customer files are not importable.
set -u
PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
export PATH
cd /

mount -t proc proc /proc 2>/dev/null
mount -t sysfs sysfs /sys 2>/dev/null
mount -t devtmpfs devtmpfs /dev 2>/dev/null
# rootfs is read-only: writable scratch is a bounded tmpfs.
mount -t tmpfs -o mode=1777,nosuid,nodev,size=64m tmpfs /tmp 2>/dev/null
mount -t tmpfs -o mode=0755,nosuid,nodev,size=1m tmpfs /mnt 2>/dev/null
SNAP=/snapshot
[ -d "$SNAP" ] || { mkdir -p /mnt/snapshot 2>/dev/null; SNAP=/mnt/snapshot; }
mount -o ro,nosuid,nodev /dev/vdb "$SNAP" 2>/dev/null

# Keep kernel messages off the serial console from here on.
echo "1 1 1 1" > /proc/sys/kernel/printk 2>/dev/null

PIDS=256
for tok in $(cat /proc/cmdline); do
  case "$tok" in
    fleet_pids=*) PIDS="${tok#fleet_pids=}" ;;
  esac
done

# pids cgroup cap (best effort; RLIMIT_NPROC below is the primary cap)
mkdir -p /sys/fs/cgroup 2>/dev/null
mount -t cgroup2 none /sys/fs/cgroup 2>/dev/null
if [ -f /sys/fs/cgroup/cgroup.controllers ]; then
  echo "+pids" > /sys/fs/cgroup/cgroup.subtree_control 2>/dev/null
  mkdir -p /sys/fs/cgroup/fleet 2>/dev/null
  echo "$PIDS" > /sys/fs/cgroup/fleet/pids.max 2>/dev/null
fi

EMPTY=e3b0c44298fc1c149afbf4c8996fb92427ae41e4649b934ca495991b7852b855

if command -v python3 >/dev/null 2>&1; then
  python3 -I - "$SNAP" <<'PYEOF'
import base64, glob, hashlib, json, os, resource, selectors, signal, stat, subprocess, sys, time

UID = GID = 65534
FSIZE_BYTES = 64 * 1024 * 1024
NOFILE = 1024
snap = sys.argv[1]

params = {}
with open("/proc/cmdline") as f:
    for tok in f.read().split():
        if tok.startswith("fleet_") and "=" in tok:
            k, v = tok.split("=", 1)
            params[k] = v


def to_int(key, default, lo, hi):
    try:
        v = int(params.get(key, default))
    except ValueError:
        v = default
    return max(lo, min(hi, v))


pids = to_int("fleet_pids", 256, 1, 65536)
cpu_ms = to_int("fleet_cpu_ms", 60000, 1, 600000)
out_max = to_int("fleet_out_max", 1024 * 1024, 0, 2 * 1024 * 1024)
argv_json = b""
state = {"console_locked": False, "no_new_privs": False, "snapshot_mounted": False}


def emit(exit_status, out=b"", err=b"", out_hash=None, err_hash=None, out_n=None, err_n=None, fault=False):
    # The only place a result line is written. Root only.
    line = "FLEET_RESULT " + json.dumps({
        "exit_status": exit_status,
        "stdout_b64": base64.b64encode(out).decode(),
        "stderr_b64": base64.b64encode(err).decode(),
        "stdout_sha256": out_hash or hashlib.sha256(out).hexdigest(),
        "stderr_sha256": err_hash or hashlib.sha256(err).hexdigest(),
        "stdout_bytes": len(out) if out_n is None else out_n,
        "stderr_bytes": len(err) if err_n is None else err_n,
        "nonce": params.get("fleet_nonce", ""),
        # Computed here over the exact argv JSON bytes that were decoded
        # and executed; not echoed from the host.
        "argv_hash": hashlib.sha256(argv_json).hexdigest(),
        "tenant_id": params.get("fleet_tenant", ""),
        "snapshot_digest": params.get("fleet_snapshot_digest", ""),
        "snapshot_mounted": state["snapshot_mounted"],
        "sandbox_fault": fault,
        "privsep": {"uid": UID, "console_locked": state["console_locked"],
                    "no_new_privs": state["no_new_privs"]},
    }, separators=(",", ":"))
    sys.stdout.write("\n" + line + "\n")
    sys.stdout.flush()
    try:
        os.tcdrain(1)
    except OSError:
        pass
    sys.exit(0)


def lock_consoles():
    nodes = {"/dev/console", "/dev/ttyS0", "/dev/kmsg", "/dev/ttyprintk"}
    for pat in ("/dev/ttyS*", "/dev/tty[0-9]*", "/dev/hvc*", "/dev/ttyAMA*"):
        nodes.update(glob.glob(pat))
    for node in sorted(nodes):
        if not os.path.lexists(node):
            continue
        os.chown(node, 0, 0, follow_symlinks=False)
        if not os.path.islink(node):
            os.chmod(node, 0o600)
        st = os.stat(node)
        if st.st_uid != 0 or stat.S_IMODE(st.st_mode) & 0o077:
            raise OSError("console node still accessible: " + node)
    for required in ("/dev/console", "/dev/ttyS0"):
        if not os.path.exists(required):
            raise OSError("missing " + required)


def probe_no_new_privs():
    # Probe in a throwaway child so PID 1's python is not restricted.
    try:
        import ctypes
        pid = os.fork()
        if pid == 0:
            try:
                libc = ctypes.CDLL(None, use_errno=True)
                os._exit(0 if libc.prctl(38, 1, 0, 0, 0) == 0 else 1)
            except BaseException:
                os._exit(1)
        return os.waitpid(pid, 0)[1] == 0
    except Exception:
        return False


def drop_privileges():
    # Runs in the child between fork and exec. Any exception aborts the
    # exec and is reported to the parent by subprocess.
    os.setsid()
    try:
        with open("/sys/fs/cgroup/fleet/cgroup.procs", "w") as f:
            f.write(str(os.getpid()))
    except OSError:
        pass
    cpu_s = max(1, -(-cpu_ms // 1000))
    resource.setrlimit(resource.RLIMIT_CPU, (cpu_s, cpu_s))
    resource.setrlimit(resource.RLIMIT_FSIZE, (FSIZE_BYTES, FSIZE_BYTES))
    resource.setrlimit(resource.RLIMIT_NOFILE, (NOFILE, NOFILE))
    resource.setrlimit(resource.RLIMIT_CORE, (0, 0))
    resource.setrlimit(resource.RLIMIT_NPROC, (pids, pids))
    os.setgroups([])
    os.setresgid(GID, GID, GID)
    os.setresuid(UID, UID, UID)
    if state["no_new_privs"]:
        import ctypes
        if ctypes.CDLL(None, use_errno=True).prctl(38, 1, 0, 0, 0) != 0:
            raise OSError("no_new_privs failed")
    if os.getresuid() != (UID, UID, UID) or os.getresgid() != (GID, GID, GID) or os.getgroups():
        raise OSError("privilege drop incomplete")
    try:
        os.setuid(0)
    except OSError:
        return
    raise OSError("privilege drop reversible")


try:
    argv_json = base64.b64decode(params.get("fleet_argv_b64", ""), validate=True)
    argv = json.loads(argv_json)
    if (not isinstance(argv, list) or not argv
            or not all(isinstance(a, str) and a and "\0" not in a for a in argv)):
        raise ValueError
except Exception:
    emit(126, err=b"fleet guest-init: bad argv", fault=True)

try:
    lock_consoles()
    state["console_locked"] = True
except Exception:
    # Fail closed: without the lockdown the result line is forgeable.
    emit(126, err=b"fleet guest-init: console lockdown failed; check not run", fault=True)

state["no_new_privs"] = probe_no_new_privs()
if not state["no_new_privs"]:
    emit(126, err=b"fleet guest-init: no_new_privs unavailable; check not run", fault=True)


def snapshot_mount_ok():
    # N1: a digest-matching image that fails to mount must not run the
    # check against an empty directory. Require a real mount at snap
    # with ro,nosuid,nodev in /proc/mounts.
    try:
        real = os.path.realpath(snap)
        with open("/proc/mounts") as f:
            for line in f:
                parts = line.split()
                if len(parts) >= 4 and parts[1] == real:
                    opts = set(parts[3].split(","))
                    return {"ro", "nosuid", "nodev"} <= opts
    except OSError:
        return False
    return False


if not snapshot_mount_ok():
    emit(126, err=b"fleet guest-init: snapshot not mounted ro,nosuid,nodev; check not run",
         fault=True)
state["snapshot_mounted"] = True

try:
    proc = subprocess.Popen(
        argv, cwd=snap, stdin=subprocess.DEVNULL, stdout=subprocess.PIPE,
        stderr=subprocess.PIPE, close_fds=True, preexec_fn=drop_privileges,
        env={"PATH": "/usr/local/bin:/usr/bin:/bin", "HOME": "/tmp", "TMPDIR": "/tmp",
             "LANG": "C.UTF-8", "FLEET_TENANT": params.get("fleet_tenant", "")})
except Exception as e:
    emit(126, err=("fleet guest-init: could not start check as uid 65534: "
                   + type(e).__name__).encode(), fault=True)

# Bounded storage, full-stream hash and byte count for each pipe.
streams = {}
sel = selectors.DefaultSelector()
for name, pipe in (("out", proc.stdout), ("err", proc.stderr)):
    os.set_blocking(pipe.fileno(), False)
    streams[name] = {"buf": bytearray(), "hash": hashlib.sha256(), "n": 0}
    sel.register(pipe, selectors.EVENT_READ, name)


def pump(timeout):
    for key, _ in sel.select(timeout):
        try:
            chunk = os.read(key.fileobj.fileno(), 65536)
        except BlockingIOError:
            continue
        if not chunk:
            sel.unregister(key.fileobj)
            continue
        s = streams[key.data]
        s["hash"].update(chunk)
        s["n"] += len(chunk)
        room = out_max - len(s["buf"])
        if room > 0:
            s["buf"] += chunk[:room]


while sel.get_map() and proc.poll() is None:
    pump(0.2)
proc.wait()
# The check has exited. Kill anything it left in its session, then give
# the pipes a short bounded drain; a straggler holding a pipe open
# cannot stall the result.
try:
    os.killpg(proc.pid, signal.SIGKILL)
except OSError:
    pass
drain_until = time.monotonic() + 1.0
while sel.get_map() and time.monotonic() < drain_until:
    pump(0.05)

rc = proc.returncode
emit(rc if rc >= 0 else 128 - rc,
     out=bytes(streams["out"]["buf"]), err=bytes(streams["err"]["buf"]),
     out_hash=streams["out"]["hash"].hexdigest(), err_hash=streams["err"]["hash"].hexdigest(),
     out_n=streams["out"]["n"], err_n=streams["err"]["n"])
PYEOF
  PYRC=$?
  if [ "$PYRC" -ne 0 ]; then
    # Root python died without exiting cleanly (it exits 0 right after
    # printing its line). This line carries no nonce, so the host
    # refuses it; if python did print a line first, the host sees two
    # markers and refuses that too. Either way the run fails closed.
    echo
    echo "FLEET_RESULT {\"exit_status\":126,\"error\":\"guest-init failed\",\"stdout_sha256\":\"$EMPTY\",\"stderr_sha256\":\"$EMPTY\"}"
  fi
else
  echo
  echo "FLEET_RESULT {\"exit_status\":126,\"error\":\"no python3 in guest\",\"stdout_sha256\":\"$EMPTY\",\"stderr_sha256\":\"$EMPTY\"}"
fi
# Firecracker stops the VMM on guest reboot (boot_args reboot=k);
# poweroff/halt would leave the vCPU halted and the VMM running.
sync
reboot -f 2>/dev/null || poweroff -f 2>/dev/null || halt -f
