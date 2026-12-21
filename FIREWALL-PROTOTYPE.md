# Transient firewall service experiment

**Recommendation** — Keep this branch experimental until a physical hotspot
and desktop authorization test passes and failed rule deletion is observable.
The baseline is `main` at `4827659`. No permanent service, dispatcher hook,
sudoers entry or Polkit policy is installed.

## Design

After NetworkManager activates the AP, Omaspot submits a single transient
system service named `omaspot-<profile UUID>.service` with `systemd-run`.
The system manager authorizes unit creation. On this machine Polkit reported
`auth_admin_keep` for `org.freedesktop.systemd1.manage-units`. That action is
broad and authorization may be cached. A single request does not guarantee
exactly one visible prompt. Passwordless sudo is only used by the test harness.

The watcher runs under a dynamic UID and receives its code by value. It
checks the D-Bus owner, active connection path, UUID, membership and state,
then signals readiness. systemd executes five fixed iptables commands after
readiness. The matching deletion commands are registered in the same unit
before any insertion. The commands use the `!` prefix to override user identity
while retaining the unit's capability bound of `CAP_NET_ADMIN`. There is no
privileged shell interpreter. The watcher has no effective capabilities and
cannot gain privileges via exec. No hotspot password is passed to the unit.

NetworkManager events wake the watcher. It exits on deactivation, removal,
manager loss or bus closure. systemd then runs the deletion commands even
if the watcher was killed. Stop does not need a second authorization for
new rules. Cleanup of previous-version marker files still uses the original
authorization path. Existing untagged UFW rules are left untouched.

## Test method

The integration test runs the real system manager on Omarchy with systemd
262, NetworkManager 1.58.1 and iptables 1.8.13 (nf_tables). A private
network namespace contains a veth pair, dummy upstream and default-drop
firewall. A private D-Bus peer simulates NetworkManager lifecycle events.
The unit joins the namespace explicitly. The test verifies the watcher
namespace and credentials and compares the full filter rule listing with
the original baseline after each teardown. A separate read-only smoke check
used the real NetworkManager connection with no firewall commands attached.

Run on an Omarchy development machine with a system manager and sudo access.
Review the test before running it. It creates temporary system units and
uses real iptables in the private namespace.

```sh
bash tests/firewall.test.sh
bash tests/backend.test.sh
bash tests/lifecycle.test.sh
```

## Results

Three consecutive integration runs passed. In each run, all of these
cases restored the baseline rules and unloaded the service.

| Case | Result |
|---|---|
| DHCP discovery, renewal, UDP DNS and forwarding | Expected packet counters advanced |
| Unrelated UDP input | Dropped |
| Duplicate service start | Rejected without duplicate rules |
| Deactivated state or removed activation | Cleaned up |
| Manager disappearance or private bus failure | Cleaned up |
| Watcher killed with SIGKILL | Cleaned up |
| One rule already missing | Remaining rules removed |
| Fifth insertion failed | First four rolled back |
| Activation UUID mismatch | Rejected five times per run |
| Disconnect while activation was in progress | Cleaned up |

An early UUID rejection test exposed a Python/Gio shutdown crash. The
watcher now verifies the activation before attaching callbacks and detaches
them before Python exits. The final runs checked the journal for unexpected
tracebacks and core dumps.

The watcher used a dynamic, non-root UID, zero effective capabilities and
`NoNewPrivileges=1`. Across the three runs it used 30.5–30.7 MiB RSS,
15.7–16.5 MiB proportional memory and about 14.2 MiB private memory.
Each five-second idle observation recorded zero CPU ticks at 100 Hz.
These are short observations of the watcher alone.

All 21 model tests, catalog checks, plugin validation, backend, lifecycle,
offline libnm, widget, language and polling tests passed. The offline
lifecycle test simulated denied authorization and verified AP rollback.
No test service or UUID-tagged rule remained on the host.

## Limits and rollout

- The integration test starts units as root. Real desktop prompt wording,
  cancellation, logout and physical-device DHCP still need a live test.
- The watcher uses memory for the duration of the hotspot. It adds no polling.
- An already missing rule must not prevent later cleanup. Individual deletion
  failures are therefore tolerated. A persistent firewall error can leave a
  rule behind. Inspect the service journal and tagged rules if this occurs.
- Killing the watcher removes the rules but can leave NetworkManager's AP up.
  A firewall reload can remove rules during an activation. The prototype does
  not recreate them automatically.
- Old untagged UFW allowances can mask a missing temporary rule. The isolated
  test excludes those allowances. The host firewall was left unchanged.

Stop the hotspot before switching versions. Use `git switch prototype/transient-firewall`
to try this branch and `git switch main` to return. A running service retains
its copy of the watcher until activation ends. No uninstall step is needed.

The unit lifecycle uses [systemd-run](https://man7.org/linux/man-pages/man1/systemd-run.1.html),
[systemd.service](https://man7.org/linux/man-pages/man5/systemd.service.5.html)
and [NetworkManager active connections](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/gdbus-org.freedesktop.NetworkManager.Connection.Active.html).
