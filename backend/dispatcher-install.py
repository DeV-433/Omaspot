"""Run only after explicit administrator approval via pkexec, with python -I."""
import base64
import fcntl
import hashlib
import os
from pathlib import Path
import re
import subprocess
import sys
import tempfile
import uuid

uid = int(os.environ["PKEXEC_UID"])
if os.geteuid() != 0 or uid <= 0:
    sys.exit("Expected a non-root caller via pkexec")
directory = Path("/etc/NetworkManager/dispatcher.d")
target = directory / f"90-omaspot-{uid}"
if directory.is_symlink() or directory.stat().st_uid or directory.stat().st_mode & 0o022:
    sys.exit("Unsafe dispatcher directory")

lock = os.open(directory, os.O_DIRECTORY | os.O_RDONLY)
fcntl.flock(lock, fcntl.LOCK_EX)
if target.is_symlink():
    sys.exit("Refusing a symlink")
header = b"#!/usr/bin/python3 -I\n# Omaspot dispatcher v1\n"
remove = sys.argv[1:] == ["remove"]
if not remove:
    _, action, wifi, upstream, profile, digest, *chunks = sys.argv
    binary = base64.b64decode("".join(chunks), validate=True)
    if (action != "install" or wifi == upstream or str(uuid.UUID(profile)) != profile
            or not all(re.fullmatch(r"[a-zA-Z0-9_.][a-zA-Z0-9_.-]{0,14}", name) for name in (wifi, upstream))
            or not re.fullmatch("[0-9a-f]{64}", digest)
            or not binary.startswith(b"\x7fELF") or b"OMASPOT2 " not in binary):
        sys.exit("Invalid dispatcher configuration")
    checksum = hashlib.sha256(binary).hexdigest()
    contents = binary + f"\nOMASPOT2 {uid} {wifi} {upstream} {profile} {digest} {checksum}\n".encode()


def owned():
    data = target.read_bytes()
    if data.startswith(header):
        return True  # Retire the original Python prototype before migration.
    return data.startswith(b"\x7fELF") and b"OMASPOT2 " in data and (
        f"\nOMASPOT2 {uid} ".encode() in data[-512:])


if target.exists() and (not target.is_file() or target.stat().st_uid
                        or target.stat().st_mode & 0o022 or not owned()):
    sys.exit("Refusing to replace an unrelated file")


def retire():
    if target.exists():
        subprocess.run([str(target), "--retire"], check=True, timeout=25)


if remove:
    retire()
    target.unlink(missing_ok=True)
    sys.exit(0)

# Stage and probe the exact approved bytes as the requesting user before
# retiring the old hook. A failed write, loader error or timeout preserves it.
fd, tmp = tempfile.mkstemp(dir=directory, prefix=".omaspot-")
try:
    with os.fdopen(fd, "wb") as out:
        out.write(contents)
        out.flush()
        os.fsync(out.fileno())
    os.chmod(tmp, 0o755)
    subprocess.run([tmp, "--probe"], user=uid, group=65534, extra_groups=[],
                   env={"PATH": "/usr/bin"}, check=True, timeout=5)
    retire()
    os.replace(tmp, target)
finally:
    Path(tmp).unlink(missing_ok=True)
