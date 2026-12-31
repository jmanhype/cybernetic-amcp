#!/usr/bin/env python3
"""Descriptor-based snapshot staging helper (slice 2, Astra R1-R3).

Invoked only via spawn_executable argv (no shell) by
Cybernetic.Sandbox.Podman, as `python3 -I snapshot_helper.py ...`
(isolated mode: no PYTHONPATH / user site / cwd on sys.path).

Ancestor resolution (Astra R2 High): every absolute path this helper
opens is resolved component-by-component starting from a descriptor
for "/", each component opened relative to its parent dir_fd with
O_NOFOLLOW|O_DIRECTORY. A symlink ancestor therefore refuses
(ELOOP) instead of redirecting resolution, and a pathname swap
after the caller validated the path cannot redirect an already-open
descriptor. Callers additionally pin expected directory identity
(st_dev, st_ino) for the allowed base, the snapshot root, the
staging base, and the wrapper; the helper fstat-verifies the opened
descriptor against that pin, so replacing an ancestor with a
different real directory between caller validation and helper open
also refuses.

Ancestor trust (Astra/Neon R3 High): symlink-freedom is not enough —
a writer who controls a renameable ancestor can swap the tree after
the copy. Every ancestor on the staging chain (and on the allowed-
base / seccomp / destination-parent chains) must therefore be owned
by root or the euid and must not be group/other-writable unless the
sticky bit restricts rename/delete to the entry owner. An untrusted
ancestor refuses (`ancestor_untrusted`) before anything is staged,
verified, ingested by Podman, or removed.

Staging identity handoff (Astra R3 High): `copy` and `copy-regular`
return the destination identity (st_dev, st_ino, mode) taken from
fstat on the destination descriptor itself, never reacquired from a
pathname. `verify-staging` re-resolves the staging pathnames
descriptor-wise and proves they still name exactly those identities
(wrapper, snapshot root, seccomp file + its SHA-256) under a trusted
ancestor chain; the caller runs it at handoff, immediately before
Podman create, and again before start. `remove-private-tree`
deletes the wrapper descriptor-relative only if the wrapper still
has the pinned identity — a replacement tree is never deleted.
Residual gaps (documented in RECEIPT.md): the helper script and
python interpreter themselves are opened by pathname by the
OS/exec (trusted operator install paths), Podman resolves the
staging bind-mount source and seccomp path by pathname at create
time (no descriptor can be handed to Podman), and a same-euid or
root writer can still rename inside the 0700 staging base between
the final verify and Podman's own open. POSIX ACLs granting write
beyond the mode bits are not inspected.

Subcommands (argv only, JSON result on stdout, exit 0 ok / 3 refused):
  copy <src> <dst> <max_bytes> <max_entries> <max_depth> <deadline_ms>
       <src_dev> <src_ino>
       <dstparent_dev> <dstparent_ino>
       [base_path base_dev base_ino]
       Returns hash/bytes/entries plus the staged root identity
       {dev, ino, mode, uid} from its own descriptor.
  ensure-private-dir <path>
       validate-or-create a 0700 dir owned by euid; ancestors must
       be trusted (above) and non-symlink directories.
       Returns the final dir identity {dev, ino}.
  make-private-dir <parent> <name> <parent_dev> <parent_ino>
       atomically create 0700 subdir (mkdir via parent dir_fd);
       parent identity pinned, ancestors trusted.
       Returns new dir identity.
  read-regular <path> <max_bytes> <dev> <ino>
       bounded descriptor read of a regular file: trusted ancestors
       and the final component opened O_NOFOLLOW (final also
       O_NONBLOCK so a FIFO cannot block open), fstat must show a
       regular file with the pinned identity, owned by root/euid
       and not group/other-writable, at most max_bytes are read
       (one extra byte proves overflow).
       Returns base64 content + sha256 + file identity/mode.
  copy-regular <src> <dst_parent> <dst_name> <max_bytes>
               <src_dev> <src_ino>
               <dstparent_dev> <dstparent_ino>
       same bounded descriptor read, written O_EXCL|O_NOFOLLOW
       0600 into the pinned private destination dir.
       Returns sha256 plus the staged file identity {dev, ino, mode}.
  verify-staging <staging_base> <wrapper_name>
                 <base_dev> <base_ino> <wrapper_dev> <wrapper_ino>
                 <snapshot_dev> <snapshot_ino> <snapshot_mode>
                 <seccomp_dev> <seccomp_ino> <seccomp_sha256>
       prove wrapper/snapshot/seccomp.json still are the pinned
       identities under a trusted ancestor chain (seccomp content
       re-hashed from its descriptor, 0600, single link).
  remove-private-tree <staging_base> <wrapper_name>
                      <base_dev> <base_ino>
                      <wrapper_dev> <wrapper_ino> <max_entries>
       descriptor-relative recursive delete of the pinned wrapper;
       refuses (deleting nothing at the top level) if the wrapper
       identity no longer matches.
"""
import base64
import errno
import hashlib
import json
import os
import stat
import sys
import time

CHUNK = 65536
DIR_FLAGS = os.O_RDONLY | os.O_DIRECTORY | os.O_NOFOLLOW | getattr(os, "O_CLOEXEC", 0)


class Refuse(Exception):
    def __init__(self, reason):
        self.reason = reason


def emit(obj, code):
    sys.stdout.write(json.dumps(obj) + "\n")
    sys.stdout.flush()
    return code


def identity_of(st):
    # (st_dev, st_ino): matches the caller's Erlang File.Stat
    # {major_device, inode}, where major_device is the raw st_dev.
    return (st.st_dev, st.st_ino)


def identity_json(st):
    dev, ino = identity_of(st)
    return {"dev": dev, "ino": ino}


def check_identity(fd, expected, reason):
    if expected is not None and identity_of(os.fstat(fd)) != expected:
        raise Refuse(reason)


def check_trusted_ancestor_fd(fd):
    """Ancestor ownership/writability invariant (Astra/Neon R3 High).

    A directory ancestor is trusted only if root or the euid owns it
    (the owner controls rename of its entries regardless of mode
    bits) and it is not group/other-writable — unless the sticky bit
    is set, which restricts rename/delete of an entry to the entry
    owner (e.g. /tmp). Anything else lets a non-owner writer swap a
    staged tree after the copy and before Podman ingestion/cleanup.
    """
    st = os.fstat(fd)
    if not stat.S_ISDIR(st.st_mode):
        raise Refuse("ancestor_untrusted")
    if st.st_uid not in (0, os.geteuid()):
        raise Refuse("ancestor_untrusted")
    if stat.S_IMODE(st.st_mode) & 0o022 and not st.st_mode & stat.S_ISVTX:
        raise Refuse("ancestor_untrusted")
    return st


def open_dir_component(parent_fd, part, reason):
    try:
        return os.open(part, DIR_FLAGS, dir_fd=parent_fd)
    except OSError:
        # O_DIRECTORY|O_NOFOLLOW on a symlink yields ENOTDIR (not
        # ELOOP) on Linux; lstat the component relative to the
        # parent descriptor to name the refusal precisely. The open
        # already refused either way -- this only labels it.
        try:
            st = os.stat(part, dir_fd=parent_fd, follow_symlinks=False)
            if stat.S_ISLNK(st.st_mode):
                raise Refuse("symlink_in_path")
        except Refuse:
            raise
        except OSError:
            pass
        raise Refuse(reason)


def split_abs(path, reason):
    if not path.startswith("/") or "\0" in path:
        raise Refuse(reason)
    parts = [p for p in path.split("/") if p not in ("", ".")]
    if any(p == ".." for p in parts):
        raise Refuse(reason)
    return parts


def open_components(parts, reason, start_fd=None, trusted=False,
                    trust_except_last=False):
    """Open a directory by walking components relative to dir_fds.

    Starts at "/" unless start_fd is given (then parts are relative
    to it and ownership of start_fd stays with the caller). Every
    component is opened O_NOFOLLOW|O_DIRECTORY relative to its
    parent descriptor: symlink ancestors refuse, never redirect.
    With trusted=True every opened component (and "/" itself) must
    also satisfy the ancestor ownership/writability invariant;
    trust_except_last exempts only the final component (the pinned
    snapshot root, whose own mode is staged, not trusted).
    """
    if start_fd is None:
        try:
            fd = os.open("/", DIR_FLAGS)
        except OSError:
            raise Refuse(reason)
        owned = True
        if trusted:
            try:
                check_trusted_ancestor_fd(fd)
            except BaseException:
                os.close(fd)
                raise
    else:
        fd = start_fd
        owned = False
    try:
        for index, part in enumerate(parts):
            next_fd = open_dir_component(fd, part, reason)
            if owned:
                os.close(fd)
            fd = next_fd
            owned = True
            if trusted and not (trust_except_last
                                and index == len(parts) - 1):
                check_trusted_ancestor_fd(fd)
        if not owned:
            # No components: duplicate so caller owns the result.
            fd = os.dup(fd)
        return fd
    except BaseException:
        if owned:
            os.close(fd)
        raise


def open_dir_path(path, reason="snapshot_not_found", trusted=False,
                  trust_except_last=False):
    return open_components(split_abs(path, reason), reason,
                           trusted=trusted,
                           trust_except_last=trust_except_last)


def check_private_dir_fd(fd):
    st = os.fstat(fd)
    if not stat.S_ISDIR(st.st_mode):
        raise Refuse("staging_base_invalid")
    if st.st_uid != os.geteuid():
        raise Refuse("staging_base_invalid")
    if stat.S_IMODE(st.st_mode) & 0o077:
        raise Refuse("staging_base_invalid")
    return st


def ensure_private_dir(path):
    parts = split_abs(path, "staging_base_invalid")
    if not parts:
        raise Refuse("staging_base_invalid")
    pfd = open_components(parts[:-1], "staging_base_invalid", trusted=True)
    try:
        name = parts[-1]
        try:
            os.mkdir(name, 0o700, dir_fd=pfd)
            created = True
        except FileExistsError:
            created = False
        except OSError:
            raise Refuse("staging_base_invalid")
        fd = open_dir_component(pfd, name, "staging_base_invalid")
        try:
            if created:
                os.fchmod(fd, 0o700)
            st = check_private_dir_fd(fd)
            result = {"ok": True}
            result.update(identity_json(st))
            return result
        finally:
            os.close(fd)
    finally:
        os.close(pfd)


def make_private_dir(parent, name, parent_identity):
    if not name or "/" in name or name in (".", ".."):
        raise Refuse("staging_base_invalid")
    pfd = open_dir_path(parent, "staging_base_invalid", trusted=True)
    try:
        check_identity(pfd, parent_identity, "staging_base_invalid")
        check_private_dir_fd(pfd)
        try:
            os.mkdir(name, 0o700, dir_fd=pfd)
        except OSError:
            raise Refuse("staging_base_invalid")
        fd = os.open(name, DIR_FLAGS, dir_fd=pfd)
        try:
            os.fchmod(fd, 0o700)
            st = check_private_dir_fd(fd)
            result = {"ok": True}
            result.update(identity_json(st))
            return result
        finally:
            os.close(fd)
    finally:
        os.close(pfd)


def open_regular_bounded(path, max_bytes, expected_identity, reason):
    """Open + fstat + bounded-read a regular file, descriptor-first.

    Ancestors resolve component-wise O_NOFOLLOW; the final component
    opens O_NOFOLLOW|O_NONBLOCK relative to its parent descriptor,
    so a FIFO/device/symlink swap cannot block or redirect the read.
    The descriptor is fstat-validated (regular, pinned identity)
    before any byte is read, and at most max_bytes+1 bytes are read
    from that same descriptor — no check-then-read pathname race.
    """
    parts = split_abs(path, reason)
    if not parts:
        raise Refuse(reason)
    pfd = open_components(parts[:-1], reason, trusted=True)
    try:
        flags = (os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0)
                 | getattr(os, "O_CLOEXEC", 0))
        try:
            fd = os.open(parts[-1], flags, dir_fd=pfd)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                raise Refuse("symlink_in_path")
            if exc.errno == errno.ENOENT:
                raise Refuse("seccomp_profile_missing")
            raise Refuse(reason)
    finally:
        os.close(pfd)
    try:
        st = os.fstat(fd)
        if not stat.S_ISREG(st.st_mode):
            raise Refuse(reason)
        check_identity(fd, expected_identity, reason)
        # The profile itself must be operator-trusted: owned by root
        # or the euid and not group/other-writable, or another writer
        # could substitute a weaker (still blacklist-passing) profile
        # before validation ever pins its identity.
        if st.st_uid not in (0, os.geteuid()):
            raise Refuse(reason)
        if stat.S_IMODE(st.st_mode) & 0o022:
            raise Refuse(reason)
        chunks = []
        total = 0
        while total <= max_bytes:
            chunk = os.read(fd, min(CHUNK, max_bytes + 1 - total))
            if not chunk:
                break
            chunks.append(chunk)
            total += len(chunk)
        if total > max_bytes:
            raise Refuse(reason)
        return b"".join(chunks), st
    finally:
        os.close(fd)


def read_regular(path, max_bytes, expected_identity):
    content, st = open_regular_bounded(
        path, max_bytes, expected_identity, "seccomp_profile_invalid")
    result = {"ok": True,
              "sha256": hashlib.sha256(content).hexdigest(),
              "bytes": len(content),
              "mode": stat.S_IMODE(st.st_mode) & 0o777,
              "content_b64": base64.b64encode(content).decode("ascii")}
    result.update(identity_json(st))
    return result


def copy_regular(src, dst_parent, dst_name, max_bytes,
                 src_identity, dst_parent_identity):
    if not dst_name or "/" in dst_name or dst_name in (".", ".."):
        raise Refuse("snapshot_copy_failed")
    content, _src_st = open_regular_bounded(
        src, max_bytes, src_identity, "seccomp_profile_invalid")
    pfd = open_dir_path(dst_parent, "staging_base_invalid", trusted=True)
    try:
        check_identity(pfd, dst_parent_identity, "staging_base_invalid")
        check_private_dir_fd(pfd)
        flags = (os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
                 | getattr(os, "O_CLOEXEC", 0))
        try:
            ofd = os.open(dst_name, flags, 0o600, dir_fd=pfd)
        except OSError:
            raise Refuse("snapshot_copy_failed")
        try:
            view = memoryview(content)
            while view:
                written = os.write(ofd, view)
                view = view[written:]
            os.fchmod(ofd, 0o600)
            # Staged-file identity from the destination descriptor
            # itself (Astra R3 High): the caller pins this, never a
            # pathname reacquisition.
            dst_st = os.fstat(ofd)
            if not stat.S_ISREG(dst_st.st_mode) or dst_st.st_nlink != 1:
                raise Refuse("snapshot_copy_failed")
            if dst_st.st_uid != os.geteuid():
                raise Refuse("snapshot_copy_failed")
            if stat.S_IMODE(dst_st.st_mode) & 0o777 != 0o600:
                raise Refuse("snapshot_copy_failed")
        finally:
            os.close(ofd)
    finally:
        os.close(pfd)
    result = {"ok": True,
              "sha256": hashlib.sha256(content).hexdigest(),
              "bytes": len(content),
              "mode": stat.S_IMODE(dst_st.st_mode) & 0o777,
              "uid": dst_st.st_uid}
    result.update(identity_json(dst_st))
    return result


class Copier:
    def __init__(self, max_bytes, max_entries, max_depth, deadline_ms):
        self.max_bytes = max_bytes
        self.max_entries = max_entries
        self.max_depth = max_depth
        self.deadline = time.monotonic() + deadline_ms / 1000.0
        self.entries = []  # (rel, kind_mode, file_hash_hex)
        self.total_bytes = 0
        self.total_entries = 0

    def check_deadline(self):
        if time.monotonic() > self.deadline:
            raise Refuse("snapshot_prepare_timeout")

    def count_entry(self):
        self.total_entries += 1
        if self.total_entries > self.max_entries:
            raise Refuse("snapshot_too_many_entries")

    @staticmethod
    def staged_dir_mode(source_mode):
        # Intended staged directory mode: exactly 0o755, whatever
        # the source mode. The staged tree is bind-mounted
        # read-only as the container workspace and read by the
        # container user (uid 10000 under --userns=auto), who is
        # neither the staged owner nor in its group; a private
        # source tree (gate copies of a 0o700 checkout) staged
        # verbatim is unreadable in-fence and the container
        # cannot even chdir to its workdir
        # (container_start_failed, measured 2026-12-13). Exact
        # normalization also makes the snapshot hash depend on
        # content and executability only, not on checkout umask.
        # The staged tree still lives inside a 0o700 wrapper
        # (and, dispatched, a 0o700 cache base), so the
        # other-read/execute bits expose nothing on the host.
        # Applied via fchmod after the subtree is copied, then
        # fstat-verified; the hash records the staged mode
        # actually on disk (Astra R2 Medium).
        # Setuid/setgid/sticky are stripped.
        return 0o755

    @staticmethod
    def staged_file_mode(source_mode):
        # Intended staged file mode: 0o755 when the source
        # carries any execute bit, else 0o644. Same rationale
        # as staged_dir_mode: the container user must be able
        # to read (and, for scripts, execute) the workspace;
        # write bits are owner-only and the mount is read-only.
        # Any-exec (not git's owner-exec only) is deliberate:
        # a group/other-exec script must stay executable
        # in-fence. Consequence (Opus modes review M1,
        # 2026-12-13): source modes are NOT a confidentiality
        # control inside the fence — a 0o600/0o700 source file
        # (and, when the helper euid can read it, even 0o000)
        # stages readable by the container user. Snapshot
        # producers must not include secrets protected only
        # by owner-only modes. Host exposure is unchanged:
        # the staged tree lives inside verified 0o700
        # ancestors (copy_tree now refuses a non-private
        # destination parent, L1).
        if source_mode & 0o111:
            return 0o755
        return 0o644

    def apply_dir_mode(self, dfd, source_mode):
        intended = self.staged_dir_mode(source_mode)
        os.fchmod(dfd, intended)
        # Full S_IMODE compare (Opus modes review L4): the
        # masked compare could not see a surviving
        # setuid/setgid/sticky bit.
        actual = stat.S_IMODE(os.fstat(dfd).st_mode)
        if actual != intended:
            raise Refuse("snapshot_copy_failed")
        return actual

    def copy_tree(self, src, dst, src_identity, dst_parent_identity,
                  base=None, base_identity=None):
        if base is not None:
            # Pin containment to descriptors: open the allowed base
            # component-wise, verify its identity, then resolve the
            # snapshot components relative to the base descriptor.
            base_parts = split_abs(base, "snapshot_not_found")
            src_parts = split_abs(src, "snapshot_not_found")
            if src_parts[:len(base_parts)] != base_parts or \
                    len(src_parts) <= len(base_parts):
                raise Refuse("snapshot_not_found")
            bfd = open_components(base_parts, "snapshot_not_found",
                                  trusted=True)
            try:
                check_identity(bfd, base_identity, "snapshot_changed_during_copy")
                sfd = open_components(
                    src_parts[len(base_parts):], "snapshot_not_found",
                    start_fd=bfd, trusted=True, trust_except_last=True)
            finally:
                os.close(bfd)
        else:
            sfd = open_dir_path(src, trusted=True, trust_except_last=True)
        try:
            check_identity(sfd, src_identity, "snapshot_changed_during_copy")
            root_mode = stat.S_IMODE(os.fstat(sfd).st_mode)
            dst_parts = split_abs(dst, "snapshot_copy_failed")
            if not dst_parts:
                raise Refuse("snapshot_copy_failed")
            pfd = open_components(dst_parts[:-1], "snapshot_copy_failed",
                                  trusted=True)
            try:
                check_identity(pfd, dst_parent_identity, "staging_base_invalid")
                # Staged modes are world-readable by design, so
                # the destination parent must itself be private
                # (Opus modes review L1): identity alone would
                # let a caller stage a readable tree under a
                # traversable parent. Production passes the
                # 0o700 wrapper; copy_regular already required
                # this for the seccomp file.
                check_private_dir_fd(pfd)
                try:
                    os.mkdir(dst_parts[-1], 0o700, dir_fd=pfd)
                except OSError:
                    raise Refuse("snapshot_copy_failed")
                dfd = os.open(dst_parts[-1], DIR_FLAGS, dir_fd=pfd)
            finally:
                os.close(pfd)
            try:
                self.walk(sfd, dfd, "", 0)
                staged_root_mode = self.apply_dir_mode(dfd, root_mode)
                self.entries.append((".", "dir:%o" % staged_root_mode, ""))
                # Staged-root identity from the destination descriptor
                # itself (Astra R3 High): this — not a later pathname
                # lstat by the caller — is the identity the hash
                # belongs to, and what verify-staging must re-prove.
                dst_st = os.fstat(dfd)
                if dst_st.st_uid != os.geteuid():
                    raise Refuse("snapshot_copy_failed")
                if stat.S_IMODE(dst_st.st_mode) != staged_root_mode:
                    raise Refuse("snapshot_copy_failed")
            finally:
                os.close(dfd)
        finally:
            os.close(sfd)
        digest = hashlib.sha256()
        for rel, kind_mode, file_hash in sorted(self.entries):
            digest.update(rel.encode() + b"\0" + kind_mode.encode() + b"\0" + file_hash.encode() + b"\n")
        result = {"ok": True, "hash": digest.hexdigest(),
                  "bytes": self.total_bytes, "entries": self.total_entries,
                  "mode": staged_root_mode, "uid": dst_st.st_uid}
        result.update(identity_json(dst_st))
        return result

    def walk(self, sfd, dfd, prefix, depth):
        if depth > self.max_depth:
            raise Refuse("snapshot_too_deep")
        self.check_deadline()
        names = []
        with os.scandir(sfd) as it:
            for entry in it:
                self.count_entry()
                names.append(entry.name)
                if len(names) > self.max_entries:
                    raise Refuse("snapshot_too_many_entries")
        for name in sorted(names):
            self.check_deadline()
            if name in (".", "..") or "/" in name or "\0" in name:
                raise Refuse("snapshot_contains_special_file")
            rel = name if not prefix else prefix + "/" + name
            try:
                st = os.stat(name, dir_fd=sfd, follow_symlinks=False)
            except OSError:
                raise Refuse("snapshot_copy_failed")
            if stat.S_ISLNK(st.st_mode):
                raise Refuse("snapshot_contains_symlink")
            elif stat.S_ISDIR(st.st_mode):
                self.copy_dir(sfd, dfd, name, rel, depth)
            elif stat.S_ISREG(st.st_mode):
                self.copy_file(sfd, dfd, name, rel, st)
            else:
                raise Refuse("snapshot_contains_special_file")

    def copy_dir(self, sfd, dfd, name, rel, depth):
        try:
            child_sfd = open_dir_component(sfd, name, "snapshot_copy_failed")
        except Refuse as exc:
            if exc.reason == "symlink_in_path":
                raise Refuse("snapshot_contains_symlink")
            raise
        try:
            st = os.fstat(child_sfd)
            if not stat.S_ISDIR(st.st_mode):
                raise Refuse("snapshot_contains_special_file")
            source_mode = stat.S_IMODE(st.st_mode)
            try:
                # Temporary 0700 while populating (a source mode like
                # 0500 must not block writing children); the intended
                # staged mode is applied + verified after the walk.
                os.mkdir(name, 0o700, dir_fd=dfd)
            except OSError:
                raise Refuse("snapshot_copy_failed")
            child_dfd = os.open(name, DIR_FLAGS, dir_fd=dfd)
            try:
                self.walk(child_sfd, child_dfd, rel, depth + 1)
                staged_mode = self.apply_dir_mode(child_dfd, source_mode)
                self.entries.append((rel, "dir:%o" % staged_mode, ""))
            finally:
                os.close(child_dfd)
        finally:
            os.close(child_sfd)

    def copy_file(self, sfd, dfd, name, rel, lst):
        if lst.st_nlink > 1:
            raise Refuse("snapshot_contains_hardlink")
        flags = (os.O_RDONLY | os.O_NOFOLLOW | getattr(os, "O_NONBLOCK", 0)
                 | getattr(os, "O_CLOEXEC", 0))
        try:
            fd = os.open(name, flags, dir_fd=sfd)
        except OSError as exc:
            if exc.errno == errno.ELOOP:
                raise Refuse("snapshot_contains_symlink")
            raise Refuse("snapshot_copy_failed")
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode):
                raise Refuse("snapshot_contains_special_file")
            if (st.st_ino, st.st_dev) != (lst.st_ino, lst.st_dev):
                raise Refuse("snapshot_changed_during_copy")
            if st.st_nlink > 1:
                raise Refuse("snapshot_contains_hardlink")
            mode = self.staged_file_mode(stat.S_IMODE(st.st_mode) & 0o777)
            out_flags = (os.O_WRONLY | os.O_CREAT | os.O_EXCL | os.O_NOFOLLOW
                         | getattr(os, "O_CLOEXEC", 0))
            try:
                ofd = os.open(name, out_flags, 0o600, dir_fd=dfd)
            except OSError:
                raise Refuse("snapshot_copy_failed")
            try:
                digest = hashlib.sha256()
                while True:
                    self.check_deadline()
                    chunk = os.read(fd, CHUNK)
                    if not chunk:
                        break
                    self.total_bytes += len(chunk)
                    if self.total_bytes > self.max_bytes:
                        raise Refuse("snapshot_too_large")
                    digest.update(chunk)
                    view = memoryview(chunk)
                    while view:
                        written = os.write(ofd, view)
                        view = view[written:]
                if os.fstat(fd).st_nlink > 1:
                    raise Refuse("snapshot_contains_hardlink")
                os.fchmod(ofd, mode)
                # Full S_IMODE compare (L4): a surviving
                # setuid/setgid bit must refuse, not mask away.
                actual = stat.S_IMODE(os.fstat(ofd).st_mode)
                if actual != mode:
                    raise Refuse("snapshot_copy_failed")
                self.entries.append((rel, "file:%o" % actual, digest.hexdigest()))
            finally:
                os.close(ofd)
        finally:
            os.close(fd)


def _single_component(name, reason):
    if not name or "/" in name or name in (".", "..") or "\0" in name:
        raise Refuse(reason)
    return name


def _open_staging_wrapper(staging_base, wrapper_name,
                          base_identity, wrapper_identity, reason):
    """Open (base_fd, wrapper_fd) descriptor-wise under trusted
    ancestors, proving both pinned identities and 0700 privacy.
    Caller closes both descriptors."""
    _single_component(wrapper_name, reason)
    bfd = open_dir_path(staging_base, "staging_base_invalid", trusted=True)
    try:
        check_identity(bfd, base_identity, "staging_identity_mismatch")
        check_private_dir_fd(bfd)
        wfd = open_dir_component(bfd, wrapper_name, reason)
        try:
            check_identity(wfd, wrapper_identity,
                           "staging_identity_mismatch")
            check_private_dir_fd(wfd)
        except BaseException:
            os.close(wfd)
            raise
        return bfd, wfd
    except BaseException:
        os.close(bfd)
        raise


def verify_staging(staging_base, wrapper_name, base_identity,
                   wrapper_identity, snapshot_identity, snapshot_mode,
                   seccomp_identity, seccomp_sha256):
    """Re-prove the staging handoff (Astra R3 High).

    The identities were returned by copy/copy-regular from their own
    destination descriptors; this resolves the pathnames Podman will
    be handed descriptor-wise (trusted ancestors, O_NOFOLLOW at every
    step) and proves they still name exactly those objects: wrapper
    and base private with pinned identity, snapshot root pinned with
    its staged mode, seccomp.json pinned, regular, single-link,
    0600, and re-hashing to the validated profile hash.
    """
    bfd, wfd = _open_staging_wrapper(
        staging_base, wrapper_name, base_identity, wrapper_identity,
        "staging_identity_mismatch")
    try:
        sfd = open_dir_component(wfd, "snapshot",
                                 "staging_identity_mismatch")
        try:
            check_identity(sfd, snapshot_identity,
                           "staging_identity_mismatch")
            st = os.fstat(sfd)
            if st.st_uid != os.geteuid():
                raise Refuse("staging_identity_mismatch")
            if stat.S_IMODE(st.st_mode) & 0o777 != snapshot_mode:
                raise Refuse("staging_identity_mismatch")
        finally:
            os.close(sfd)
        flags = (os.O_RDONLY | os.O_NOFOLLOW
                 | getattr(os, "O_NONBLOCK", 0)
                 | getattr(os, "O_CLOEXEC", 0))
        try:
            fd = os.open("seccomp.json", flags, dir_fd=wfd)
        except OSError:
            raise Refuse("staging_identity_mismatch")
        try:
            st = os.fstat(fd)
            if not stat.S_ISREG(st.st_mode) or st.st_nlink != 1:
                raise Refuse("staging_identity_mismatch")
            check_identity(fd, seccomp_identity,
                           "staging_identity_mismatch")
            if st.st_uid != os.geteuid():
                raise Refuse("staging_identity_mismatch")
            if stat.S_IMODE(st.st_mode) & 0o777 != 0o600:
                raise Refuse("staging_identity_mismatch")
            digest = hashlib.sha256()
            total = 0
            while True:
                chunk = os.read(fd, CHUNK)
                if not chunk:
                    break
                total += len(chunk)
                if total > 1024 * 1024:
                    raise Refuse("staging_identity_mismatch")
                digest.update(chunk)
            if digest.hexdigest() != seccomp_sha256:
                raise Refuse("staging_identity_mismatch")
        finally:
            os.close(fd)
        return {"ok": True}
    finally:
        os.close(wfd)
        os.close(bfd)


def _remove_contents(dfd, depth, budget):
    """Descriptor-relative recursive delete below dfd. Symlinks are
    unlinked, never followed; directories are opened O_NOFOLLOW and
    identity-checked against their lstat before rmdir."""
    if depth > 64:
        raise Refuse("staging_remove_failed")
    with os.scandir(dfd) as it:
        names = [entry.name for entry in it]
    for name in names:
        budget[0] -= 1
        if budget[0] < 0:
            raise Refuse("staging_remove_failed")
        if name in (".", "..") or "/" in name or "\0" in name:
            raise Refuse("staging_remove_failed")
        try:
            st = os.stat(name, dir_fd=dfd, follow_symlinks=False)
        except OSError:
            raise Refuse("staging_remove_failed")
        if stat.S_ISDIR(st.st_mode):
            child = open_dir_component(dfd, name, "staging_remove_failed")
            try:
                if identity_of(os.fstat(child)) != identity_of(st):
                    raise Refuse("staging_remove_failed")
                _remove_contents(child, depth + 1, budget)
            finally:
                os.close(child)
            try:
                now = os.stat(name, dir_fd=dfd, follow_symlinks=False)
                if identity_of(now) != identity_of(st):
                    raise Refuse("staging_remove_failed")
                os.rmdir(name, dir_fd=dfd)
            except Refuse:
                raise
            except OSError:
                raise Refuse("staging_remove_failed")
        else:
            try:
                os.unlink(name, dir_fd=dfd)
            except OSError:
                raise Refuse("staging_remove_failed")


def remove_private_tree(staging_base, wrapper_name, base_identity,
                        wrapper_identity, max_entries):
    """Delete the pinned wrapper tree (Astra R3 High: cleanup must
    not pathname-delete whatever now sits at the wrapper path).
    If the wrapper identity no longer matches, nothing is deleted
    and the refusal is reported — a replacement tree, and the
    original wherever it was moved to, are left untouched."""
    if max_entries <= 0:
        raise Refuse("staging_remove_failed")
    bfd, wfd = _open_staging_wrapper(
        staging_base, wrapper_name, base_identity, wrapper_identity,
        "staging_remove_failed")
    try:
        _remove_contents(wfd, 0, [max_entries])
        # Bind the final rmdir to the pinned identity as closely as
        # the pathname API allows: the name must still resolve (via
        # the pinned base descriptor) to the wrapper we emptied.
        # Inside the 0700 base only euid/root can rename, which is
        # the documented residual.
        try:
            now = os.stat(wrapper_name, dir_fd=bfd, follow_symlinks=False)
        except OSError:
            raise Refuse("staging_remove_failed")
        if identity_of(now) != wrapper_identity:
            raise Refuse("staging_remove_failed")
        os.close(wfd)
        wfd = None
        try:
            os.rmdir(wrapper_name, dir_fd=bfd)
        except OSError:
            raise Refuse("staging_remove_failed")
        return {"ok": True}
    finally:
        if wfd is not None:
            os.close(wfd)
        os.close(bfd)


def parse_identity(argv, i):
    return (int(argv[i]), int(argv[i + 1]))


def main(argv):
    try:
        cmd = argv[1]
        if cmd == "copy":
            src, dst = argv[2], argv[3]
            max_bytes, max_entries, max_depth, deadline_ms = (int(x) for x in argv[4:8])
            if min(max_bytes, max_entries, max_depth, deadline_ms) <= 0:
                raise Refuse("snapshot_copy_failed")
            src_identity = parse_identity(argv, 8)
            dst_parent_identity = parse_identity(argv, 10)
            base = base_identity = None
            if len(argv) > 12:
                base = argv[12]
                base_identity = parse_identity(argv, 13)
            result = Copier(max_bytes, max_entries, max_depth,
                            deadline_ms).copy_tree(
                                src, dst, src_identity, dst_parent_identity,
                                base, base_identity)
        elif cmd == "ensure-private-dir":
            result = ensure_private_dir(argv[2])
        elif cmd == "make-private-dir":
            result = make_private_dir(argv[2], argv[3], parse_identity(argv, 4))
        elif cmd == "read-regular":
            result = read_regular(argv[2], int(argv[3]), parse_identity(argv, 4))
        elif cmd == "copy-regular":
            result = copy_regular(argv[2], argv[3], argv[4], int(argv[5]),
                                  parse_identity(argv, 6),
                                  parse_identity(argv, 8))
        elif cmd == "verify-staging":
            result = verify_staging(
                argv[2], argv[3],
                parse_identity(argv, 4), parse_identity(argv, 6),
                parse_identity(argv, 8), int(argv[10]),
                parse_identity(argv, 11), argv[13])
        elif cmd == "remove-private-tree":
            result = remove_private_tree(
                argv[2], argv[3],
                parse_identity(argv, 4), parse_identity(argv, 6),
                int(argv[8]))
        else:
            raise Refuse("snapshot_copy_failed")
        return emit(result, 0)
    except Refuse as exc:
        return emit({"ok": False, "error": exc.reason}, 3)
    except Exception:
        return emit({"ok": False, "error": "snapshot_copy_failed"}, 3)


if __name__ == "__main__":
    sys.exit(main(sys.argv))
