# Omaspot firewall dispatcher

The native dispatcher is included in `main`. It met the one-time setup
goal in the simulated lifecycle and requires no resident watcher. Desktop
authorization, a physical hotspot and logout still need live verification.
The last revision before the dispatcher integration was `4827659`.
Performance comparisons use the Python dispatcher at `b0b9ce1`.

## User experience

The first start with UFW installed shows the proposed Wi-Fi/Ethernet pair.
A bar quick start opens the same confirmation. Cancel leaves sharing off.
**Install and start** authorizes an administrator operation through Polkit.
The approval is specific to the user, hotspot UUID, interface pair and exact
helper contents. One pair is supported per user. Changing hardware replaces
that approval. Recreating the profile for new credentials, band or channel
preserves its UUID.

The unprivileged Python setup script compiles a private snapshot of
`dispatcher.c` with GCC and libnm, discards the build directory, and passes
the resulting bytes to the installer in the same Polkit request. The
installer stages a root-owned ELF with the approval appended, probes it
under the caller UID, retires the previous hook and replaces it atomically.
The initial transition from Python requires approval. A changed interface
pair or UUID reuses the same binary with a new approval. The ordinary start
path verifies the executable and source fingerprints as the user. It needs
neither GCC nor the Python setup script running on every event.

Normal operation uses NetworkManager events. The hook verifies the live AP
mode, user permissions, shared IPv4 configuration, Ethernet uplink, route and
subnet. It records the rollback address in root-owned runtime state before
adding five UUID-tagged rules. Startup waits up to eight seconds for the
dispatcher to confirm the matching NetworkManager activation path and UUID.
A previous acknowledgment cannot confirm a reused activation path.
An unconfirmed activation is taken down. Cleanup retains its retry record if
a deletion fails.

## Automatic removal

Omarchy leaves the plugin directory in place on disable. On uninstall it
deletes, moves or unlinks the entry. The dispatcher checks for that entry
under the approved user's `~/.config/omarchy/plugins` on network events.
It reads no plugin code or settings from the home directory.

The first observed absence triggers rule cleanup. After successful cleanup
the helper records a monotonic timestamp in /run. On a subsequent event at
least 60 seconds later, it rechecks absence and removes its runtime state
and its own root-owned script under the installer lock. A failed cleanup
retains the script and retry record. No extra authorization is requested.

- No event means no check. Reboot resets the grace period. An observed
  return cancels retirement. Moving the plugin can interrupt sharing and
  leaving it moved across both checks looks like an uninstall.
- A dangling plugin symlink counts as present. An inaccessible or symlinked
  parent prevents automatic removal. Use explicit removal for nonstandard
  installations or branch changes.

## Verification

Three consecutive privileged integration runs passed on Omarchy. Each ran
the installed `nm-dispatcher` executable and real IPv4 packet filters in
private mount, PID and network namespaces with a private D-Bus. The test
overlaid the dispatcher directories and /run with temporary filesystems.
It invoked the installer as root with a simulated caller UID. It used
synthetic NetworkManager events and substituted the live radio observations
for positive tests. The unmodified hook rejected an absent AP.

| Test | Result |
|---|---|
| First setup plus five more starts with settings changes | One mocked installation request total |
| Changed radio, stale approval, updated helper | Reapproval required |
| Setup cancellation and stale readiness record | Startup blocked or rolled back |
| Duplicate up, reapply, delayed down | Exactly five active rules preserved |
| Normal down and same-radio recovery after missed down | Baseline filter rules restored |
| Incorrect UUID, adapter, mode, permissions, route or subnet | No rules granted |
| DHCP discovery and renewal, UDP DNS and Ethernet forwarding | Expected packet counters advanced |
| Unrelated UDP input | Dropped |
| Injected partial insertion failure | Prior insertions rolled back |
| Broken source, invalid executable or cancelled setup | No replacement installed |
| Python upgrade, changed radio and five regular restarts | Migration passed, build reused for radio change and restarts |
| Forced kill after four insertions | Four rules remained until the next down event, then all cleared |
| Failed deletion | Retry record retained, uninstall blocked until successful recovery |
| Real Omarchy disable and remove commands with simulated shell IPC | Disable preserved the helper, removal triggered delayed cleanup |
| Temporary move, unavailable parent and dangling symlink | No premature retirement |
| Missing rule during batch deletion | Individual cleanup restored baseline |
| Replacement, repeated removal, symlink and unrelated-file protection | Passed |

The isolated Quickshell test covered quick start, cancellation, approval,
start, stop and removal against a fake backend. The offline libnm test
verified profile creation and UUID reuse. All 21 model tests, backend,
lifecycle, translations, widget reload and plugin validation checks passed.
No Omaspot hook, runtime directory or tagged rule was found on the host
after testing. Existing untagged UFW entries were preserved.

## Cost and limitations

Neither version keeps a dispatcher process resident. The native hook uses
libnm directly and batches both insertion and deletion with
`iptables-restore --noflush`. Failed deletion falls back to exact individual
operations. The speedup includes these implementation changes.

For the original C version at `7fa8b34`, three paired runs on x86_64 measured 20 events per scenario after one
warmup, then repeated separately for memory. The table gives the median
of the three medians, Python followed by C. CPU includes command children.
Peak PSS samples only the dispatcher via /proc at approximately 0.2 ms
intervals and can miss short peaks. Earlier process-tree measurements
included children and used different radio fixtures.

| Scenario | Wall ms (Python → C) | CPU ms (Python → C) | Peak PSS MiB (Python → C) |
|---|---:|---:|---:|
| Unrelated event | 11.99 → 5.42 | 11.75 → 5.17 | 5.19 → 1.02 |
| Real libnm, no AP on private bus | 89.94 → 8.18 | 89.11 → 8.24 | 18.73 → 1.47 |
| Simulated activation | 34.62 → 20.57 | 34.67 → 22.26 | 7.80 → 1.26 |
| Simulated teardown | 35.68 → 18.18 | 27.61 → 10.35 | 7.79 → 1.18 |

Activation wall medians ranged from 34.41–34.80 ms for Python and
20.50–20.69 ms for C. Teardown ranged from 35.32–38.48 and 17.13–18.73 ms
respectively. These direct calls exclude dispatcher D-Bus delivery and
replace the live AP lookup on positive paths. They do not measure time
until a phone can connect.

Ordinary startup verification increased from 1.64 to 4.72 ms (median of
three 50-call averages). Adding that check to the simulated activation
gives an estimated 36.26 versus 25.29 ms for those two components.
Five production builds including pkg-config took 294–312 ms with a
295 ms median. The stripped ELF was 26,752 bytes before approval data.
Maximum child RSS during compilation was about 87 MiB. Installation and
Polkit time are separate.

### Follow-up optimization

The dispatcher now reads IPv4 addresses with `getifaddrs` and checks all
five existing rules in one restore operation. It rejects multiple IPv4
addresses, including aliases, and skips live queries on repeated down
events once the journal is gone.

In a separate single-CPU test, 60 pairs alternated the original and updated
C binaries in one private network namespace. With a simulated AP and real
packet filters, median activation went from 7.45 to 5.95 ms and reapply
from 8.72 to 4.53 ms. Both improved in all 60 pairs. Teardown improved
in 39 pairs and was more variable. Separate sequential runs varied with
host load, so compare measurements within the same test.

### Direct route lookup

The helper now uses Linux rtnetlink to check the chosen interface before
and after adding rules. This replaces two external route queries while
preserving the check for a more specific route overriding Ethernet.

In 60 single-CPU pairs alternating the previous version (`febe9a9`) with
this version, median activation fell from 6.08 to 4.16 ms and reapply from
4.61 to 3.60 ms. The new version was faster in 60 and 54 pairs respectively.
Median teardown was 12.54 versus 10.43 ms with only 38 wins. The private
namespace used real kernel routes and filters with a simulated Wi-Fi AP.

## Limitations

- A dispatcher depends on receiving an event. If NetworkManager crashes
  without sending one, there is no independent watcher to immediately
  remove rules. A later relevant event, explicit removal or reboot can
  recover. This is a disadvantage compared with the transient prototype.
- Installation authorizes a Python installer and the locally built executable
  as root. Fingerprints detect changes but do not authenticate the source
  or toolchain. Review the code and trust the local build environment
  before approving. No passwordless
  sudo rule, generic Polkit exemption or systemd service is installed.
- The one-request result counts backend requests, not actual password
  dialogs. Desktop policy, NetworkManager permissions or interrupted
  pre-upgrade rule cleanup can introduce separate prompts.
- If the previous hook cannot run its retirement routine, replacement stops
  to preserve recovery state. Repair the old runtime dependencies first.
- A custom subnet outside NetworkManager's 10.42.x.0/24 range is rejected.
  Existing untagged UFW rules can mask failures during live device testing.
- The desktop prompt, physical Wi-Fi clients, actual logout and reboot
  have not been exercised. A live acceptance test should include each,
  plus verifying that no tagged rules survive a normal stop.

## Reproduce and roll back

Run `bash tests/lifecycle.test.sh` for mocked authorization and
`bash tests/polling.sh` in Omarchy for the panel flow. Inspect and run
`bash tests/firewall.test.sh` on a development host with sudo access for the
isolated integration test. Run `SANITIZE=1 bash tests/firewall.test.sh`
for AddressSanitizer and UBSan. Both passed. The fixture simulates partial
insertion failures by writing individual rules. Production uses one batch.
Run `bash tests/compare-dispatchers.sh` with both baseline commits
(`b0b9ce1` and `7fa8b34`) available locally for sequential benchmarks and
legacy migration. These tests do not require installing the helper
on the host.

Before rolling back to `4827659`, stop the hotspot and choose **Remove
firewall integration** in the panel or run `backend/omaspotctl remove-dispatcher`.
Switching revisions leaves the plugin directory in place, so automatic
removal will not trigger. If already uninstalled, allow automatic removal
or restore the current version to run the removal command immediately.

NetworkManager documents the event ordering and forced disconnect behavior
in its [dispatcher reference](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/NetworkManager-dispatcher.html).
