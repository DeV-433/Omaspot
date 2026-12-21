"""Unprivileged setup. Pass immutable snapshots through the existing Polkit request."""
import base64
import hashlib
import os
from pathlib import Path
import subprocess
import sys
import tempfile

here = Path(__file__).parent
target, wifi, upstream, profile = sys.argv[1:]
target = Path(target)
source = (here / "dispatcher.c").read_bytes()
flags = "-std=gnu17 -O2 -Wall -Wextra -Wformat=2 -Werror=format-security -D_FORTIFY_SOURCE=3 -fstack-protector-strong -fPIE -pie -Wl,-z,relro,-z,now -s"
digest = hashlib.sha256(source + Path(__file__).read_bytes()).hexdigest()
uid = os.getuid()
expected = f"OMASPOT2 {uid} {wifi} {upstream} {profile} {digest}"


def installed():
    try:
        st = target.lstat()
        if st.st_uid or st.st_mode != 0o100755:
            return None, False
        binary, line, end = target.read_bytes().rsplit(b"\n", 2)
        record, checksum = line.decode("ascii").rsplit(" ", 1)
        if (end or not record.startswith(f"OMASPOT2 {uid} ") or not record.endswith(" " + digest)
                or hashlib.sha256(binary).hexdigest() != checksum
                or subprocess.run([target, "--probe"], timeout=3).returncode):
            return None, False
        return binary, record == expected
    except (ValueError, OSError, subprocess.TimeoutExpired):
        return None, False


def compile_hook():
    with tempfile.TemporaryDirectory(prefix="omaspot-") as tmp:
        out = Path(tmp) / "dispatcher"
        libs = subprocess.check_output(["pkg-config", "--cflags", "--libs", "libnm"], text=True)
        subprocess.run(["gcc", *flags.split(), "-x", "c", "-", "-o", out, *libs.split()],
                       input=source, check=True, timeout=60)
        return out.read_bytes()


binary, approved = installed()
if approved:
    sys.exit(0)
if not binary:
    try:
        binary = compile_hook()
    except (OSError, subprocess.SubprocessError) as error:
        print(error, file=sys.stderr)
        sys.exit(43)
installer = (here / "dispatcher-install.py").read_text()
payload = base64.b64encode(binary).decode("ascii")
# Linux limits the size of each argv element, particularly for ARM64 ELF files.
chunks = [payload[i:i+60000] for i in range(0, len(payload), 60000)]
if subprocess.run(["pkexec", "--user", "root", "/usr/bin/python3", "-I", "-c", installer,
                   "install", wifi, upstream, profile, digest, *chunks]).returncode:
    sys.exit(1)
if not installed()[1]:
    sys.exit(44)
