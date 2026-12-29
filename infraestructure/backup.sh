#!/usr/bin/env bash
# Encrypted backup of the cluster and the Docker services, one file per service.
# Databases are copied consistently and every file is checked. Old runs are deleted only after a
# run without errors.
#
# Anything with data that is not covered is reported with "⚠️  not covered". When that happens, add
# it here, or to IGNORED if it needs no backup. `backup.sh --check` only runs that review.
#
# Hosts, destination and keys live outside git, in the file below: MASTER, TOWER, DEST, RECIPIENT
# and IDENTITY (age or SSH key files) and KEEP_MONTHS. Its whole folder is backed up, encrypted.
# That file is also copied unencrypted next to the backups, so it must not hold any secret.
set -uo pipefail

CONFIG="${CONFIG:-$HOME/.config/homelab/backup.env}"
[ -r "$CONFIG" ] || { echo "❌ Missing configuration: $CONFIG"; exit 1; }
# shellcheck source=/dev/null
. "$CONFIG"
: "${MASTER:?}" "${TOWER:?}" "${DEST:?}" "${RECIPIENT:?}" "${IDENTITY:?}" "${KEEP_MONTHS:?}"
export PATH="/opt/homebrew/bin:$PATH"

# Host paths mounted by containers or pods that need no backup, as regular expressions:
# sockets and system paths, the public repo checked out by doco-cd, and the media library.
IGNORED='^/(run|var/run|dev|sys|proc|lib/modules)(/|$)|^/etc/(localtime|timezone|machine-id)$|^/var/lib/docker/volumes/doco-cd_data/|^/home/pabpereza/media$'

[ -d "$(dirname "$DEST")" ] || { echo "❌ Destination not found: $DEST"; exit 1; }

RUN="$(date +%F_%H%M)"
WORK="$(mktemp -d "${TMPDIR:-/tmp}/homelab-backup.XXXXXX")"
trap 'rm -rf "$WORK"' EXIT
FAILED=()

remote() { # host, script on stdin, args...
  local host="$1"; shift
  ssh -o BatchMode=yes -o ConnectTimeout=10 -o ServerAliveInterval=15 "$host" \
    "sudo -n bash -c $(printf '%q' "$(cat)") backup $(printf '%q ' "$@")" </dev/null
}

save() { # name, command...: encrypts its stdout and checks that the result can be opened
  local out="$WORK/$1.tar.gz.age" name="$1"; shift
  if "$@" | age -R "$RECIPIENT" -o "$out" 2>"$WORK/err" \
    && age -d -i "$IDENTITY" "$out" 2>>"$WORK/err" | tar -tzf - >/dev/null 2>>"$WORK/err"; then
    echo "✅ $name ($(du -h "$out" | cut -f1 | tr -d ' '))"
  else
    echo "❌ $name"; grep -v 'quantum' "$WORK/err"; rm -f "$out"; FAILED+=("$name")
  fi
}

k3s_state() {
  remote "$MASTER" <<'R'
set -euo pipefail; umask 077
S=/var/lib/rancher/k3s/server
T=$(mktemp -d /var/lib/rancher/k3s/backup.XXXXXX); trap 'rm -rf "$T"' EXIT
mkdir -p "$T/server/db"
python3 - "$S/db/state.db" "$T/server/db/state.db" <<'P'
import sqlite3, sys
a = sqlite3.connect("file:%s?mode=ro" % sys.argv[1], uri=True); b = sqlite3.connect(sys.argv[2])
a.backup(b); r = b.execute("pragma integrity_check").fetchone()[0]; b.close()
sys.exit(0 if r == "ok" else "integrity: " + r)
P
cp -a "$S/token" "$S/tls" "$S/cred" "$T/server/"
cp -a /etc/rancher/k3s/config.yaml "$T/"
k3s --version | head -1 > "$T/k3s-version.txt"
tar -C "$T" -czf - .
R
}

# Copies directories (name=path) into one tar. SQLite databases go through SQLite's own backup,
# PostgreSQL containers are dumped, and Elasticsearch and services that lock their database are
# paused for the second their copy takes.
dirs() { # host, container:pg..., name=path...
  remote "$@" <<'R'
set -euo pipefail; umask 077
T=$(mktemp -d /var/tmp/homelab-backup.XXXXXX); PAUSED=""
trap '[ -z "$PAUSED" ] || docker unpause "$PAUSED" >/dev/null; rm -rf "$T"' EXIT
for a in "$@"; do
  case "$a" in
    pg:*) c="${a#pg:}"
      docker exec "$c" sh -c 'pg_dumpall -U "${POSTGRES_USER:-postgres}"' > "$T/$c.sql"
      grep -q 'PostgreSQL database cluster dump complete' "$T/$c.sql" ;;
    redis:*) docker exec "${a#redis:}" redis-cli save >/dev/null ;;
    pause:*) PAUSED="${a#pause:}"; docker pause "$PAUSED" >/dev/null ;;
    unpause:*) docker unpause "$PAUSED" >/dev/null; PAUSED="" ;;
    *) n="${a%%=*}"; p="${a#*=}"
      # A file can vanish while a live directory is copied: try twice before giving up
      cp -a "$p" "$T/$n" || { rm -rf "${T:?}/$n"; sleep 2; cp -a "$p" "$T/$n"; }
      python3 - "$p" "$T/$n" <<'P'
import os, shutil, sqlite3, subprocess, sys, time
src, dst = sys.argv[1:]

def online(s, d):  # SQLite's own backup, while the service keeps writing
    uri = "file:%s?mode=ro" % s.replace("%", "%25").replace("?", "%3f").replace("#", "%23")
    a = sqlite3.connect(uri, uri=True, timeout=5)
    try:
        a.execute("select count(*) from sqlite_master").fetchone()  # raises if it is locked
        b = sqlite3.connect(d); a.backup(b); b.close()
    finally: a.close()

def paused(s, d):  # some services lock their database: pause them while the file is copied
    ids = []
    if "/docker/volumes/" in s:
        vol = s.split("/docker/volumes/")[1].split("/")[0]
        ids = subprocess.check_output(["docker", "ps", "-q", "--filter", "status=running", "--filter", "volume=" + vol], text=True).split()
    try:
        for i in ids: subprocess.check_call(["docker", "pause", i], stdout=subprocess.DEVNULL)
        shutil.copyfile(s, d)
        if os.path.exists(s + "-wal"): shutil.copyfile(s + "-wal", d + "-wal")
    finally:
        for i in ids: subprocess.call(["docker", "unpause", i], stdout=subprocess.DEVNULL, stderr=subprocess.DEVNULL)

def clean(d, base=True):
    for x in ([d] if base else []) + [d + "-wal", d + "-shm", d + "-journal"]:
        if os.path.exists(x): os.unlink(x)

found = []
for root, _, files in os.walk(dst):
    for f in files:
        d = os.path.join(root, f)
        if os.path.islink(d) or not os.path.isfile(d): continue
        with open(d, "rb") as h:
            if h.read(16) == b"SQLite format 3\0": found.append(d)
for d in found:
    s = os.path.join(src, os.path.relpath(d, dst)); st = os.stat(d); r = "?"
    for copy in (online, paused, paused):
        clean(d)
        try:
            copy(s, d)
            b = sqlite3.connect(d); b.execute("pragma journal_mode=delete")
            r = b.execute("pragma quick_check").fetchone()[0]; b.close()
        except sqlite3.Error as e: r = str(e)
        if r == "ok": break
        time.sleep(1)
    if r != "ok": sys.exit("%s: %s" % (s, r))
    clean(d, base=False)
    os.chown(d, st.st_uid, st.st_gid); os.chmod(d, st.st_mode & 0o7777)
P
      ;;
  esac
done
tar -C "$T" -czf - .
R
}

CHECK=""; [ "${1:-}" != "--check" ] || CHECK=1
echo "📦 Backup $RUN"
[ -n "$CHECK" ] || save k3s k3s_state

# Persistent volumes of the cluster: "ns pvc node-ip path"
PVS="$(remote "$MASTER" <<'R'
k3s kubectl get pv,nodes,pvc,pods -A -o json | python3 -c '
import json, sys
items = json.load(sys.stdin)["items"]
ip = {n["metadata"]["name"]: a["address"] for n in items if n["kind"] == "Node"
      for a in n["status"]["addresses"] if a["type"] == "InternalIP"}
seen = set()
for v in items:
    m = v["metadata"]; ns = m.get("namespace", "")
    if v["kind"] == "PersistentVolumeClaim" and v["status"].get("phase") != "Bound":
        print("! cluster: PVC %s/%s is not bound" % (ns, m["name"]))
    if v["kind"] == "Pod" and ns not in ("kube-system", "metallb-system"):
        for x in v["spec"].get("volumes", []):
            if "hostPath" in x: seen.add("! path %s cluster: hostPath in namespace %s" % (x["hostPath"]["path"], ns))
for x in sorted(seen): print(x)
for v in items:
    if v["kind"] != "PersistentVolume" or v["status"]["phase"] != "Bound": continue
    s = v["spec"]; c = s["claimRef"]
    path = (s.get("local") or s.get("hostPath") or {}).get("path", "?")
    try: node = s["nodeAffinity"]["required"]["nodeSelectorTerms"][0]["matchExpressions"][0]["values"][0]
    except (KeyError, IndexError): node = "?"
    print(c["namespace"], c["name"], ip.get(node, "?"), path)'
R
)" || FAILED+=("k3s-pv-list")
while read -r ns pvc ip path; do
  [ -n "$ns" ] && [ "$ns" != "!" ] || continue
  [ -z "$CHECK" ] || { echo "• k3s-pv-$ns-$pvc"; continue; }
  if [ "$ip" = "?" ] || [ "$path" = "?" ]; then
    echo "❌ k3s-pv-$ns-$pvc: unknown volume type"; FAILED+=("k3s-pv-$ns-$pvc"); continue
  fi
  save "k3s-pv-$ns-$pvc" dirs "$ip" "$pvc=$path"
done <<< "$PVS"

# Tower: "project args..." for every service with volumes
PLAN="$(remote "$TOWER" <<'R'
python3 - <<'P'
import json, subprocess
def j(*c): return json.loads(subprocess.check_output(c) or "[]")
ids = subprocess.check_output(["docker", "ps", "-aq"], text=True).split()
special = {}; seen = set(); owner = {}
for c in j("docker", "inspect", *ids):
    img = c["Config"]["Image"].split("/")[-1].split(":")[0]; name = c["Name"][1:]
    if c["State"]["Status"] != "running": seen.add("! tower: container %s is %s" % (name, c["State"]["Status"]))
    project = (c["Config"].get("Labels") or {}).get("com.docker.compose.project") or name
    for m in c["Mounts"]:
        if m["Type"] == "volume": owner.setdefault(m["Name"], project)
        if m["Type"] == "bind" and m["RW"]: seen.add("! path %s tower: bind mount of %s" % (m["Source"], name))
        if m["Type"] == "volume" and c["State"]["Status"] == "running" and img in ("postgres", "redis", "elasticsearch"): special[m["Name"]] = (img, name)
names = subprocess.check_output(["docker", "volume", "ls", "-q"], text=True).split()
plan = {}
for v in j("docker", "volume", "inspect", *names):
    # Volumes created by hand have no Compose label: the container that uses them decides
    p = owner.get(v["Name"]) or (v.get("Labels") or {}).get("com.docker.compose.project")
    if not p:
        if len(v["Name"]) == 64: continue  # anonymous leftover
        p = v["Name"]
    copy = "%s=%s" % (v["Name"], v["Mountpoint"]); img, c = special.get(v["Name"], (None, None))
    plan.setdefault(p, []).extend({"postgres": ["pg:" + str(c)], "redis": ["redis:" + str(c), copy],
        "elasticsearch": ["pause:" + str(c), copy, "unpause:"]}.get(img, [copy]))
for x in sorted(seen): print(x)
for p in sorted(plan): print(p, *plan[p])
P
R
)" && [ -n "$PLAN" ] || FAILED+=("torre-list")
while read -r project args; do
  [ -n "$project" ] && [ "$project" != "!" ] || continue
  [ -z "$CHECK" ] || { echo "• torre-$project"; continue; }
  # shellcheck disable=SC2086  # volume names have no spaces
  save "torre-$project" dirs "$TOWER" $args
done <<< "$PLAN"
# "! path <path> <message>" can be silenced with IGNORED; "! <message>" cannot
while read -r mark kind rest; do
  [ "$mark" = "!" ] || continue
  if [ "$kind" = "path" ]; then
    [[ "${rest%% *}" =~ $IGNORED ]] && continue
    echo "⚠️  not covered: ${rest#* } (${rest%% *})"
  else
    echo "⚠️  not covered: $kind $rest"
  fi
done <<< "$PVS
$PLAN"
if [ -n "$CHECK" ]; then [ ${#FAILED[@]} -eq 0 ]; exit; fi

local_config() { tar -C "$(dirname "$CONFIG")" -czf - .; }
save local-config local_config
save torre-secrets dirs "$TOWER" secrets=/opt/secrets

rm -f "$WORK/err"
OUT="$DEST/$RUN"
mkdir -p "$OUT" && cp "$WORK"/*.age "$OUT/" && (cd "$WORK" && shasum -a 256 ./*.age) > "$OUT/SHA256SUMS" \
  && (cd "$OUT" && shasum -a 256 -c --quiet SHA256SUMS) || FAILED+=("copy-to-destination")
cp "$CONFIG" "$(dirname "$DEST")/" || FAILED+=("config")
echo "📁 $OUT ($(du -sh "$WORK" | cut -f1 | tr -d ' '))"

if [ ${#FAILED[@]} -gt 0 ]; then
  echo "❌ Failed: ${FAILED[*]}. Old backups are kept."
  exit 1
fi

LIMIT="$(date -v-"${KEEP_MONTHS}"m +%F)"
for d in "$DEST"/*/; do
  n="$(basename "$d")"
  if [[ "$n" =~ ^[0-9]{4}-[0-9]{2}-[0-9]{2}_[0-9]{4}$ ]] && [[ "${n%_*}" < "$LIMIT" ]]; then
    echo "🗑️  $n (older than $KEEP_MONTHS months)"; rm -rf "$d"
  fi
done
echo "✅ Backup finished"
