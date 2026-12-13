#!/bin/bash

set -euo pipefail
source "$(cd -- "$(dirname -- "${BASH_SOURCE[0]}")" && pwd)/base-test.sh"

# aurora-restore prepares putting macOS back from Omarchy. The tool is
# Aurora's, staged unchanged; this checks how the package ships it.
require_command python3
tmp=$(mktemp -d)
trap 'rm -rf "$tmp"' EXIT
stage=$tmp/stage
bash "$ROOT/install" "$stage"

library=$stage/usr/lib/aurora-whole-disk
for file in aurora_restore.py apple_remote.py aurora_whole_disk.py apfs_ro.py; do
  [[ -f $library/$file ]] || fail "$file is staged beside the tool it shares a library with"
done
[[ -x $stage/usr/bin/aurora-restore ]] || fail "the command is staged"
grep -Fqx 'exec /usr/bin/python3 -I /usr/lib/aurora-whole-disk/aurora_restore.py "$@"' "$stage/usr/bin/aurora-restore" ||
  fail "the command runs the staged tool in isolated mode"
python3 -I -m py_compile "$library/aurora_restore.py" "$library/apple_remote.py" || fail "the tool compiles"
help=$(python3 -I "$library/aurora_restore.py" --help) || fail "the tool starts from its staged directory"
for command in list plan apply cancel dfu-help; do
  [[ $help == *"$command"* ]] || fail "the tool offers $command"
done
pass "aurora-restore is staged with its library and starts"

# Nothing may start it: putting macOS back is only ever the owner's command.
if grep -rqs 'aurora-restore' "$stage/usr/lib/systemd" "$stage/usr/share/libalpm" 2>/dev/null; then
  fail "no unit or hook runs aurora-restore"
else
  pass "no unit or hook runs aurora-restore"
fi

help=$(python3 -I "$library/aurora_restore.py" dfu-help) || fail "the staged tool prints its DFU help"
if [[ $help == *"Omarchy included"* && $help != *"Aurora"* ]]; then
  pass "aurora-restore's messages say Omarchy"
else
  fail "aurora-restore's messages say Omarchy"
fi

# An encrypted root, which first boot makes, is shrunk inside its volume.
LIBRARY=$library python3 - <<'PY' || fail "the staged tool plans beside an encrypted root"
import os, sys
sys.path.insert(0, os.environ["LIBRARY"])
import aurora_restore as restore
import aurora_whole_disk as tool

MIB, GIB = 1 << 20, 1 << 30
stub = {"node": "/dev/x1", "uuid": "A", "type": tool.APFS, "start": MIB, "size": 100 * MIB, "name": "stub"}
root = {"node": "/dev/x2", "uuid": "R", "type": tool.LINUX, "start": 101 * MIB, "size": 40 * GIB, "name": "root"}
recovery = {"node": "/dev/x3", "uuid": "S", "type": tool.RECOVERY, "start": root["start"] + root["size"],
            "size": 5 * MIB, "name": "recovery"}
gpt = {"disk": "/dev/x", "first": MIB, "last": recovery["start"] + 6 * MIB, "sector": 4096,
       "parts": [stub, root, recovery]}
crypt = {"node": "/dev/dm-0", "name": "root", "part": "/dev/x2", "offset": 16 * MIB,
         "length": root["size"] - 16 * MIB}
arguments = dict(min_size=GIB, root_devs=["/dev/x2"], mounts=lambda node: [], fstab=set())
plan = restore.plan_alongside(gpt, {"esp": "E"}, None, 20 * GIB, crypt=crypt, **arguments)["shrink"]
assert plan["crypt"]["node"] == "/dev/dm-0", plan
assert plan["crypt"]["offset"] + plan["crypt"]["fs"] <= plan["to"] < root["size"], plan
plain = restore.plan_alongside(gpt, {"esp": "E"}, None, 20 * GIB, **arguments)["shrink"]
assert "crypt" not in plain and plain["to"] == plan["to"], plain
PY
pass "the staged tool shrinks the file system inside a LUKS root, and a plain root as before"
