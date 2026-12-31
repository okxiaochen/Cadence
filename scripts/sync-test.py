#!/usr/bin/env python3
"""The Mac app and the Linux server keeping one set of tasks between them.

    scripts/web-dev.sh --reseed      the scratch app, on made-up tasks
    scripts/server-dev.sh            the server, on its own set of the same
    scripts/sync-test.py             this, against both

The real app and the real image, over a real connection — which is then cut,
because what matters most about this is what happens when it is. `SyncTests`
is where the rules for putting two histories together are checked; here it is
whether anything carries them.

Leaves the scratch app on its own again, holding both sets of tasks.
"""
import json
import os
import subprocess
import sys
import time
import urllib.request

APP, SERVER, NAME = "http://127.0.0.1:8791", "http://127.0.0.1:8792", "cadence-server-dev"
WORK = os.environ.get("CADENCE_DEV_DIR", "/tmp/cadence-web")
TOOL = WORK + "/Cadence Scratch.app/Contents/Helpers/cadence"
failed = 0


def run(*command, **extra):
    result = subprocess.run(command, capture_output=True, text=True, env={**os.environ, **extra})
    if result.returncode:
        sys.exit(f"{' '.join(command[-4:])}: {result.stderr.strip()}")
    return result.stdout


def server(*words):
    return run("docker", "exec", NAME, "cadence", *words)


def mac(*words):
    return run(TOOL, *words, CADENCE_DB=WORK + "/demo.sqlite")


def http(base, path, body=None, headers=None):
    data = None if body is None else body.encode()
    with urllib.request.urlopen(urllib.request.Request(base + path, data=data, headers=headers or {}), timeout=30) as r:
        return r.read().decode(), r.headers


def sync(ask=None):
    return json.loads(http(APP, "/debug/sync", ask)[0])


def call(base, action, args, headers=None):
    reply = json.loads(http(base, "/api/call", json.dumps({"action": action, "args": args}), headers)[0])
    if not reply["ok"]:
        sys.exit(f"{action}: {reply['error']}")
    return reply["result"]


def tasks(cadence):
    found = set()
    for name in ("anytime", "today", "upcoming", "logbook"):
        for section in json.loads(cadence("task", "list", "--list", name, "--completed", "--json")).get("sections", []):
            for t in section["tasks"]:
                found.add((t["fullId"], t["title"], t["status"], t["dueAt"], t["estimateMinutes"],
                           tuple(sorted(t["tags"])), (t["project"] or {}).get("name")))
    return found


def titles(cadence):
    return {task[1] for task in tasks(cadence)}


def check(what, test, within=15):
    global failed
    started = time.time()
    while time.time() - started < within:
        if test():
            print(f"  ok    {what} ({time.time() - started:.1f}s)")
            return
        time.sleep(0.05)
    failed += 1
    print(f"  FAIL  {what}\n          the app says {sync()}")


def settled():
    now = sync()
    return "upToDate" in now["status"] and now["waiting"] == 0


def agree():
    return settled() and tasks(mac) == tasks(server)


sync("leave")
before = len(tasks(mac) | tasks(server))
link = json.loads(server("device", "add", "--json", "--host", "127.0.0.1", "--port", "8792"))["links"][0]
sync(link)
check("a Mac with tasks joins a server with tasks, and both have all of them",
      lambda: agree() and len(tasks(mac)) == before)
names = [t["name"].lower() for t in json.loads(mac("tag", "list", "--json"))["tags"]]
offered = json.loads(http(APP, "/debug/sync", "offer")[0])["result"]
check("Settings on the Mac offers the server's address, not the Mac's", lambda: offered["link"].startswith(SERVER + "/pair#") and len(offered["digits"]) == 6)
check("and lists the server's devices", lambda: len(json.loads(http(APP, "/debug/sync", "devices")[0])["result"]) >= 1)
check("a tag both of them had is one tag", lambda: len(names) == len(set(names)))

# A browser on the server is what an iPad is.
code = json.loads(server("device", "add", "--json"))["secret"]
_, headers = http(SERVER, "/pair", json.dumps({"code": code, "name": "Sync check"}), {"Origin": SERVER})
ipad = {"Cookie": headers["Set-Cookie"].split(";")[0]}
made = call(SERVER, "createTask", {"text": "From the iPad ~20m tomorrow 3pm"}, ipad)
check("what an iPad files is on the Mac at once", lambda: "From the iPad" in titles(mac), 5)
call(APP, "createTask", {"text": "From the window #typed"})
check("what the window files is on the server at once", lambda: "From the window" in titles(server), 5)
mac("task", "add", "From the Mac's shell")
check("what the cadence command files on the Mac gets there too", lambda: "From the Mac's shell" in titles(server))
server("task", "add", "From the server's shell")
check("and what it files on the server comes back", lambda: "From the server's shell" in titles(mac))

call(APP, "undo", {})
check("undoing it in the window takes it off the server", lambda: "From the window" not in titles(server) and agree())

# A server starts itself again when it first hears whose tasks it has, and an
# exchange that meets that should not cost anybody five seconds.
run("docker", "stop", "-t", "0", NAME)
call(APP, "createTask", {"text": "While it was starting"})
time.sleep(0.4)
run("docker", "start", NAME)
check("a server that was only starting again is caught up with in a moment",
      lambda: "While it was starting" in titles(server), 4)
sync("now")
check("and both are the same after it", agree)

run("docker", "stop", "-t", "2", NAME)
# Usually the connection is closed and the app knows in a second. Now and then
# nobody closes it, as when a machine loses its power, and then only the time a
# question may take gives it away.
check("with the server gone, the app says so and goes on", lambda: "unreachable" in sync()["status"], 60)
call(APP, "createTask", {"text": "Filed on a train"})
mac("task", "add", "Filed in a tunnel")
check("and counts what is waiting", lambda: sync()["waiting"] >= 2 and "Filed on a train" in titles(mac))
run("docker", "start", NAME)
check("when it is back, everything goes across by itself", lambda: {"Filed on a train", "Filed in a tunnel"} <= titles(server) and agree(), 40)

run("docker", "pause", NAME)
check("a server that goes silent without hanging up is noticed too", lambda: "unreachable" in sync()["status"], 60)
run("docker", "unpause", NAME)
check("and found again", lambda: "upToDate" in sync()["status"], 40)

devices = json.loads(server("device", "list", "--json"))["devices"]
mine = max((d for d in devices if d["name"] != "Sync check"), key=lambda d: d["added"])
server("device", "remove", mine["id"])
mac("task", "add", "After being removed")
check("a Mac taken off the server's list is told, and stops asking", lambda: "refused" in sync()["status"])
held = tasks(mac)
sync("leave")
check("and keeps every task it had", lambda: sync()["status"] == "off" and tasks(mac) == held)

print(f"\n{failed} failed" if failed else "\nAll passed")
sys.exit(1 if failed else 0)
