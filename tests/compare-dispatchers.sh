#!/usr/bin/env bash
# Reuse each version's own mock and isolated installation protocol.
set -euo pipefail
cd "$(dirname "$0")/.."
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
for version in b0b9ce1 7fa8b34 native; do
  echo "$version"
  dir="$tmp/$version"
  mkdir "$dir"
  if [[ $version == native ]]; then
    cp -r tests backend "$dir/"
    # Exercise the migration path using the real previous hook.
    git show b0b9ce1:backend/dispatcher.py |
      sed "s/APPROVAL = None/APPROVAL = (65534, 'wlan0', 'eth0', '11111111-1111-4111-8111-111111111111')/" >"$dir/legacy"
    sed -i '/^# Unmodified dispatcher/i install -m755 legacy "$target"' "$dir/tests/firewall.test.sh"
  else
    git archive "$version" tests backend | tar -x -C "$dir"
    cp tests/dispatcher-bench.py "$dir/tests/"
  fi
  cat >"$dir/warm" <<'WARM'
cp -r backend "$HOME/"
cd "$HOME"
setpriv --reuid=65534 --regid=65534 --clear-groups bash -ec '
source backend/omaspotctl
PROFILE_UUID=11111111-1111-4111-8111-111111111111
LOG_FILE=/dev/null
configure_dispatcher wlan0 eth0 ""
start=$EPOCHREALTIME
for i in {1..50}; do configure_dispatcher wlan0 eth0 ""; done
awk -v a="$start" -v b="$EPOCHREALTIME" "BEGIN {print (b-a)*20, \"ms wall per warm verification\"}"
'
cd - >/dev/null
WARM
  sed -i '/^\[\[ ! -e \$state\/ready \]\]$/a source ./warm; python3 tests/dispatcher-bench.py "$target" "$PROFILE_UUID" real' "$dir/tests/firewall.test.sh"
  sed -i '/^# Measure the installed process/,$d; /^other=2222/,$d' "$dir/tests/firewall.test.sh"
  cat >>"$dir/tests/firewall.test.sh" <<'INNER'
python3 tests/dispatcher-bench.py "$target" "$PROFILE_UUID" simulated
[[ $(iptables -S) == "$baseline" ]]
admin remove
INNER
  bash "$dir/tests/firewall.test.sh" | grep -E 'wall|PSS'
done
