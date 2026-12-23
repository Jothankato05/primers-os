#!/bin/bash
# Tests for tools/publish-release.sh: with a fake gh that keeps the releases
# in a JSON file and can make uploads fail the way GitHub's did, so no
# network and no token.
set -euo pipefail
here="$(cd "$(dirname "${BASH_SOURCE[0]}")/.." && pwd)"
publish="$here/tools/publish-release.sh"
work=$(mktemp -d)
trap 'rm -rf "$work"' EXIT
fails=0
pass() { echo "PASS  $1"; }
fail() { echo "FAIL  $1"; sed 's/^/      /' "$work/out"; fails=$((fails + 1)); }

mkdir -p "$work/bin" "$work/files"
cat > "$work/bin/gh" <<'FAKE'
#!/usr/bin/env python3
# "gh api": GET lists, POST releases, POST assets, DELETE an asset, PATCH.
# plan.json holds what the next uploads do: ok, error (an unfinished file is
# left behind), late (error, but the file arrived), corrupt, nodigest
import hashlib, json, os, re, subprocess, sys
work = os.environ["FAKE_WORK"]
db = json.load(open(f"{work}/db.json"))
args = sys.argv[2:]
method, path, expr, source = "GET", None, None, None
while args:
    a = args.pop(0)
    if a == "-X": method = args.pop(0)
    elif a == "--jq": expr = args.pop(0)
    elif a == "--input": source = args.pop(0)
    elif a == "-H": args.pop(0)
    elif a in ("--paginate", "--silent"): pass
    else: path = a
def save():
    json.dump(db, open(f"{work}/db.json", "w"))
def out(value):
    if expr:
        sys.stdout.write(subprocess.run(["jq", "-r", expr], input=json.dumps(value), text=True,
                                        capture_output=True, check=True).stdout)
def release(i):
    return next(r for r in db["releases"] if r["id"] == int(i))
def log(line):
    open(f"{work}/log", "a").write(line + "\n")
if method == "GET" and path == "repos/acme/os/releases?per_page=100":
    out(db["releases"])
elif method == "GET" and (m := re.fullmatch(r"repos/acme/os/releases/(\d+)/assets\?per_page=100", path)):
    assets = release(m[1])["assets"]
    out(assets)
    for a in assets:                     # a digest that comes late
        if "later" in a: a["digest"] = a.pop("later")
    save()
elif method == "POST" and path == "repos/acme/os/releases":
    r = json.load(sys.stdin); r.update(id=100, assets=[]); db["releases"].append(r); save()
    log(f"create draft={r['draft']} target={r.get('target_commitish')}"); out(r)
elif method == "POST" and (m := re.fullmatch(r"https://uploads\.github\.com/repos/acme/os/releases/(\d+)/assets\?name=(.+)", path)):
    r = release(m[1]); data = open(source, "rb").read()
    if any(a["name"] == m[2] for a in r["assets"]):
        sys.exit("gh: Validation Failed (HTTP 422): already_exists")
    plan = db["plan"].pop(0) if m[2].endswith(".iso") and db["plan"] else "ok"
    db["next"] += 1
    a = dict(id=db["next"], name=m[2], state="uploaded", size=len(data),
             digest="sha256:" + hashlib.sha256(data).hexdigest())
    if plan == "error": a.update(state="starter", digest=None)
    if plan == "corrupt": a["digest"] = "sha256:" + "0" * 64
    if plan == "nodigest": a.update(later=a["digest"], digest=None)
    r["assets"].append(a); save()
    log(f"upload {m[2]} {plan} public={not r['draft']}")
    if plan in ("error", "late"): sys.exit("<!DOCTYPE html><title>Unicorn!</title> (HTTP 502)")
elif method == "DELETE" and (m := re.fullmatch(r"repos/acme/os/releases/assets/(\d+)", path)):
    for r in db["releases"]:
        r["assets"] = [a for a in r["assets"] if a["id"] != int(m[1])]
    save(); log(f"delete {m[1]}")
elif method == "PATCH" and (m := re.fullmatch(r"repos/acme/os/releases/(\d+)", path)):
    p = json.load(sys.stdin); release(m[1]).update(p); save()
    log(f"patch draft={p['draft']} target={p.get('target_commitish')}")
else:
    sys.exit(f"unexpected: {method} {path}")
FAKE
chmod +x "$work/bin/gh"
export PATH="$work/bin:$PATH" GITHUB_REPOSITORY=acme/os FAKE_WORK="$work" RETRY_WAIT=0

cd "$work/files"
echo "the image" > os.iso; echo "sums" > SHA256SUMS; echo "notes" > ../notes.md
sha() { echo "sha256:$(sha256sum "$1" | cut -d' ' -f1)"; }
asset() { printf '{"id":%s,"name":"%s","state":"%s","size":%s,"digest":%s}' "$@"; }
sums=$(asset 1 SHA256SUMS uploaded 5 "\"$(sha SHA256SUMS)\"")

# reset RELEASES PLAN
reset() {
    printf '{"releases":[%s],"plan":%s,"next":10}' "$1" "${2:-[]}" > "$work/db.json"
    : > "$work/log"
}
# public ID-less release for the tag, with these assets
public() { printf '{"id":7,"tag_name":"v1.0.0-rc3","draft":false,"prerelease":true,"assets":[%s]}' "$1"; }
# run NAME WANT_EXIT JQ [TAG]: the exit code, and JQ true on the releases after it
run() {
    local rc=0
    "$publish" "${4:-v1.0.0-rc3}" ../notes.md os.iso SHA256SUMS > "$work/out" 2>&1 || rc=$?
    if [ "$rc" -eq "$2" ] && jq -e ".releases | $3" "$work/db.json" > /dev/null; then
        pass "$1"
    else
        echo "exit $rc, want $2" >> "$work/out"; cat "$work/log" >> "$work/out"; fail "$1"
    fi
}
# logged NAME LINES: exactly these calls that change something
logged() { if [ "$(cat "$work/log")" = "$2" ]; then pass "$1"; else cp "$work/log" "$work/out"; fail "$1"; fi; }
complete='.[0].assets | (map(.name) | sort) == ["SHA256SUMS","os.iso"] and all(.state == "uploaded")'

export TARGET=abc
reset ""
run "a new pre-release is published with every file" 0 \
    ".[0].draft == false and .[0].prerelease and .[0].body == \"notes\n\" and ($complete)"
logged "it is hidden until the last file is up; a new tag names its commit" \
"create draft=True target=abc
upload os.iso ok public=False
upload SHA256SUMS ok public=False
patch draft=False target=abc"

TARGET=""
reset ""
run "on a tag made by hand" 0 '.[0].draft == false'
logged "no commit is named" \
"create draft=True target=None
upload os.iso ok public=False
upload SHA256SUMS ok public=False
patch draft=False target=None"

reset "" '["error","error"]'
run "an upload that fails twice is tried again, and what it left is removed" 0 ".[0].draft == false and ($complete)"

reset "" '["error","error","error","error","error"]'
run "an upload that keeps failing: the run fails and the release stays hidden" 1 '.[0].draft == true'

reset "" '["late"]'
run "an upload that arrived despite an error answer counts" 0 ".[0].draft == false and ($complete)"
[ "$(grep -c 'upload os.iso' "$work/log")" -eq 1 ] && pass "it isn't sent again" || fail "it isn't sent again"

reset "" '["corrupt"]'
run "a file that arrived damaged is replaced before the release is public" 0 ".[0].assets | all(.digest != \"sha256:$(printf '0%.0s' {1..64})\")"

reset "" '["nodigest"]'
run "a SHA-256 that GitHub gives late is waited for" 0 ".[0].draft == false and ($complete)"

reset ""
run "a final release is complete but stays a draft" 0 ".[0].draft == true and .[0].prerelease == false and ($complete)" v1.0.0

broken=$(public "$sums,$(asset 2 os.iso starter 4 null)")
reset "$broken"
run "an existing release is refused without FINISH" 1 'length == 1'
logged "and nothing is changed" ""

export FINISH=true
reset "$broken"
run "FINISH completes a public release whose ISO upload failed (v1.0.0-rc3)" 0 "$complete"
logged "only the missing file is uploaded" \
"delete 2
upload os.iso ok public=True"

reset "$(public "$sums,$(asset 2 os.iso uploaded 10 '"sha256:beef"')")"
run "FINISH never replaces a public ISO that differs" 1 '.[0].assets[1].digest == "sha256:beef"'
logged "and nothing is changed" ""

reset "$(public "$(asset 1 SHA256SUMS uploaded 5 '"sha256:beef"')")"
run "FINISH uploads nothing next to public checksums of another build" 1 '.[0].assets | length == 1'
logged "and nothing is changed" ""

reset "$(public "$sums" | sed 's/"draft":false/"draft":true/')"
run "FINISH completes a draft and makes it public" 0 ".[0].draft == false and ($complete)"

reset "$(public ""),$(public "")"
run "two releases for the tag are refused" 1 'length == 2'

rm os.iso; reset ""
run "a missing file: nothing is created" 1 'length == 0'

echo
if [ "$fails" -eq 0 ]; then echo "all passed"; else echo "$fails failed"; exit 1; fi
