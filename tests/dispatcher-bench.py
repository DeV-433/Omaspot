"""Run inside the private namespace of firewall.test.sh only."""
import os
from pathlib import Path
import resource
from statistics import median
import subprocess
import sys
import time

target, uuid, mode = sys.argv[1:]
assert os.getpid() != 1 and Path("/run/test/dispatcher.log").exists()
link = Path("/run/link")
state = Path("/run/omaspot-65534")
env = dict(os.environ, CONNECTION_UUID=uuid)
events = ["unrelated", "absent"] if mode == "real" else ["up", "reapply", "down"]


def run(name, memory):
    if name == "up":
        link.touch()
    elif name == "down":
        link.unlink()
    iface = "other0" if name == "unrelated" else "wlan0"
    action = name if mode != "real" else "up"
    before = resource.getrusage(resource.RUSAGE_CHILDREN)
    start = time.monotonic_ns()
    p = subprocess.Popen([target, iface, action], env=env, stderr=subprocess.DEVNULL)
    peak = 0
    if memory:
        rollup = Path(f"/proc/{p.pid}/smaps_rollup")
        while p.poll() is None:
            try:
                for line in rollup.read_text().splitlines():
                    if line.startswith("Pss:"):
                        peak = max(peak, int(line.split()[1]))
            except (OSError, ProcessLookupError):
                pass
            time.sleep(0.0002)
    rc = p.wait()
    elapsed = (time.monotonic_ns() - start) / 1e6
    after = resource.getrusage(resource.RUSAGE_CHILDREN)
    cpu = (after.ru_utime + after.ru_stime - before.ru_utime - before.ru_stime) * 1000
    assert rc == (1 if name == "absent" else 0), (name, rc)
    assert (state / "ready").exists() == (name in ("up", "reapply"))
    return elapsed, cpu, peak / 1024


for memory in (False, True):
    rows = {name: [] for name in events}
    for _ in range(21):
        for name in events:
            rows[name].append(run(name, memory))
    for name, samples in rows.items():
        wall, cpu, pss = map(median, zip(*samples[1:]))
        print(name, f"{pss:.2f} MiB PSS" if memory else f"{wall:.2f} ms wall, {cpu:.2f} ms CPU")
