# Omaspot dispatcher prototype

**Recommendation** — Keep this branch experimental. It meets the one-time
setup goal in the simulated lifecycle and requires no resident watcher.
Test desktop authorization, a real AP and logout before considering a merge.
The baseline is `main` at `4827659`.

## User experience

The first start with UFW installed shows the proposed Wi-Fi/Ethernet pair.
A bar quick start opens the same confirmation. Cancel leaves sharing off.
**Install and start** authorizes an administrator operation through Polkit.
The approval is specific to the user, hotspot UUID, interface pair and exact
helper contents. One pair is supported per user. Changing hardware replaces
that approval. Recreating the profile for new credentials, band or channel
preserves its UUID.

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
| Fifth insertion failed | Prior insertions rolled back |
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

There is no persistent Omaspot firewall process. NetworkManager starts a
short-lived Python process even for unrelated events. Across three runs of
five samples each, median execution times ranged from 12.4–13.1 ms for unrelated
events, 34–36 ms for activation and 34.4–38.4 ms for teardown. The earlier
prototype measured 85–91 ms for teardown. The dispatcher now deletes all
five tagged rules with one no-flush iptables-restore invocation and falls
back to individual deletions on failure. These numbers
exclude D-Bus delivery and substitute simulated radio data for live libnm
queries. They are not end-to-end hotspot timings.

- A dispatcher depends on receiving an event. If NetworkManager crashes
  without sending one, there is no independent watcher to immediately
  remove rules. A later relevant event, explicit removal or reboot can
  recover. This is a disadvantage compared with the transient prototype.
- Installation authorizes a Python installer and the supplied helper code
  as root. Review both files before granting that permission. No passwordless
  sudo rule, generic Polkit exemption or systemd service is installed.
- The one-request result counts backend requests, not actual password
  dialogs. Desktop policy, NetworkManager permissions or interrupted
  pre-upgrade rule cleanup can introduce separate prompts.
- A custom subnet outside NetworkManager's 10.42.x.0/24 range is rejected.
  Existing untagged UFW rules can mask failures during live device testing.
- The desktop prompt, physical Wi-Fi clients, actual logout and reboot
  have not been exercised. A live acceptance test should include each,
  plus verifying that no tagged rules survive a normal stop.

## Reproduce and roll back

Run `bash tests/lifecycle.test.sh` for mocked authorization and
`bash tests/polling.sh` in Omarchy for the panel flow. Inspect and run
`bash tests/firewall.test.sh` on a development host with sudo access for the
isolated integration test. These tests do not require installing the helper
on the host.

To try the prototype, switch to `prototype/dispatcher-firewall`. If you
install the integration, stop the hotspot and choose **Remove firewall
integration** before switching back to `main`. The equivalent command on
this branch is `backend/omaspotctl remove-dispatcher`. Switching branches leaves the
plugin directory in place. If already uninstalled, allow automatic removal
or restore this branch to run the removal command immediately.

NetworkManager documents the event ordering and forced disconnect behavior
in its [dispatcher reference](https://networkmanager.pages.freedesktop.org/NetworkManager/NetworkManager/NetworkManager-dispatcher.html).
