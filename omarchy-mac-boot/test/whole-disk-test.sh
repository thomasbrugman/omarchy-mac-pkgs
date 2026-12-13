#!/bin/bash

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# aurora-whole-disk claims the space Recovery's `aura remove-macos` freed. The
# tool is Aurora's, staged unchanged; this checks how the package ships it.
require_command python3
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
stage=$tmp/stage
bash "$ROOT/install" "$stage"

library=$stage/usr/lib/aurora-whole-disk
[[ -f $library/aurora_whole_disk.py && -f $library/apfs_ro.py ]] || fail "the tool and its APFS reader are staged together"
[[ -x $stage/usr/bin/aurora-whole-disk ]] || fail "the command is staged"
grep -Fqx 'exec /usr/bin/python3 -I /usr/lib/aurora-whole-disk/aurora_whole_disk.py "$@"' "$stage/usr/bin/aurora-whole-disk" ||
  fail "the command runs the staged tool in isolated mode"
python3 -I -m py_compile "$library/aurora_whole_disk.py" "$library/apfs_ro.py" || fail "the tool compiles"
help=$(python3 -I "$library/aurora_whole_disk.py" --help) || fail "the tool starts from its staged directory"
for command in plan move claim; do
  [[ $help == *"$command"* ]] || fail "the tool offers $command"
done
pass "aurora-whole-disk is staged with its library and starts"

messages=$(PYTHONPATH=$library python3 -c '
import aurora_whole_disk as tool
group = "326D29E1-E8AC-4D6E-BD52-753C93AE5386"
print(tool.PRODUCT)
print(tool.owner_problem(False, None, group)["problem"])
print(tool.owner_problem(True, None, group)["problem"])
') || fail "the staged tool reports its messages"
[[ $messages == "Omarchy"$'\n'* && $messages == *"Omarchy Installer → Utilities → Create Recovery Account…"* ]] ||
  fail "the tool's messages name Omarchy"
if [[ $messages == *"Aurora"* ]]; then
  fail "the tool's messages do not send an Omarchy owner to Aurora"
fi
pass "the tool's messages say Omarchy"

units=$stage/usr/lib/systemd/system
for unit in move claim; do
  grep -Fq 'ExecStart=/usr/bin/aurora-whole-disk '"$unit"' --yes' "$units/aurora-whole-disk-$unit.service" ||
    fail "aurora-whole-disk-$unit.service runs the staged command"
done
[[ $(readlink "$units/sysinit.target.wants/aurora-whole-disk-move.service") == "../aurora-whole-disk-move.service" ]] ||
  fail "the move unit is wanted by sysinit.target"
[[ $(readlink "$units/multi-user.target.wants/aurora-whole-disk-claim.service") == "../aurora-whole-disk-claim.service" ]] ||
  fail "the claim unit is wanted by multi-user.target"
grep -Fxq 'WantedBy=sysinit.target' "$units/aurora-whole-disk-move.service" &&
  grep -Fxq 'WantedBy=multi-user.target' "$units/aurora-whole-disk-claim.service" ||
  fail "the shipped links match each unit's [Install] section"
pass "both units are enabled by the package, on a Mac that updates as on a new image"

# Without Recovery's record neither unit may run: an ordinary boot is untouched.
grep -Fxq 'ConditionPathExists=|/boot/efi/aurora/whole-disk/removed.json' "$units/aurora-whole-disk-claim.service" ||
  fail "the claim unit waits for Recovery's record where Omarchy mounts the ESP"
grep -Eq '^ConditionPathExists=\|/proc/device-tree/chosen/asahi,efi-system-partition$' "$units/aurora-whole-disk-move.service" ||
  fail "the move unit runs only on a Mac that names its ESP"
grep -Fxq 'ExecStopPost=-/usr/bin/aurora-whole-disk thaw' "$units/aurora-whole-disk-move.service" ||
  fail "a move that is killed thaws the root"
pass "the units do nothing without Recovery's record"

# An encrypted root is moved as it is; a plain partition is never added to it.
PYTHONPATH=$library python3 - <<'PY' || fail "the staged tool handles an encrypted root"
import aurora_whole_disk as tool

assert tool.parse_crypt_table("0 2097152 crypt aes-xts-plain64 :64:logon:x 0 259:6 32768") == (32768 * 512, 2097152 * 512)
for table in ("0 100 linear 259:6 0", "0 100 crypt aes-xts-plain64 :64:logon:x 8 259:6 32768",
              "0 100 crypt a k 0 259:6 0\n100 100 crypt a k 0 259:6 100"):
    try:
        tool.parse_crypt_table(table)
    except tool.Refusal:
        continue
    raise SystemExit(f"accepted: {table}")
PY
pass "the staged tool reads a LUKS root's mapping and refuses any other"
