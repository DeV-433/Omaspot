"""Run only after explicit administrator approval via pkexec, with python -I."""
import fcntl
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
header = "#!/usr/bin/python3 -I\n# Omaspot dispatcher v1\n"
remove = sys.argv[1:] == ["remove"]
if not remove:
    _, action, wifi, upstream, profile, source = sys.argv
    if (action != "install" or wifi == upstream or str(uuid.UUID(profile)) != profile
            or not all(re.fullmatch(r"[a-zA-Z0-9_.][a-zA-Z0-9_.-]{0,14}", name) for name in (wifi, upstream))
            or not source.startswith(header) or source.count("APPROVAL = None") != 1):
        sys.exit("Invalid dispatcher configuration")
    config = (uid, wifi, upstream, profile)
    contents = source.replace("APPROVAL = None", "APPROVAL = " + repr(config))
    compile(contents, str(target), "exec")

if target.exists():
    if (not target.is_file() or target.stat().st_uid or target.stat().st_mode & 0o022
            or not target.read_text().startswith(header)):
        sys.exit("Refusing to replace an unrelated file")
    subprocess.run([str(target), "--retire"], check=True, timeout=25)

if remove:
    target.unlink(missing_ok=True)
    sys.exit(0)

with tempfile.NamedTemporaryFile("w", dir=directory, prefix=".omaspot-", delete=False) as tmp:
    tmp.write(contents + "\n")
try:
    os.chmod(tmp.name, 0o755)
    os.replace(tmp.name, target)
finally:
    Path(tmp.name).unlink(missing_ok=True)
