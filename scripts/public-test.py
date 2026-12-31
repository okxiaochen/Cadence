#!/usr/bin/env python3
"""What a stranger on the internet gets out of the server, which is nothing.

    scripts/public-test.py            against the image that goes to Fly, here
    scripts/public-test.py https://…  against one that is already there; only
                                      asks, adds nobody and floods nothing

Runs the `fly` image on 127.0.0.1:8793 with made-up tasks, and takes it away.
"""
import concurrent.futures, json, socket, ssl, subprocess, sys, time, urllib.parse

ROOT = __file__.rsplit("/", 2)[0]
remote = sys.argv[1].rstrip("/") if len(sys.argv) > 1 else None
NAME, PORT = "cadence-public-check", 8793
ADDRESS = remote or "https://tasks.example.com"
HOST = urllib.parse.urlparse(ADDRESS).netloc
failed = 0


def check(what, ok, seen=""):
    global failed
    print(f"  {'ok   ' if ok else 'FAIL '} {what}" + ("" if ok else f"   {seen!r}"), flush=True)
    failed += not ok


def connect(timeout=15):
    if not remote:
        return socket.create_connection(("127.0.0.1", PORT), timeout)
    return ssl.create_default_context().wrap_socket(socket.create_connection((HOST, 443), timeout), server_hostname=HOST)


def hear(s):
    data = b""
    try:
        while chunk := s.recv(65536):
            data += chunk
    except (ConnectionResetError, socket.timeout):
        pass
    head, _, body = data.partition(b"\r\n\r\n")
    lines = head.decode("latin1").split("\r\n")
    headers = {k.lower(): v.strip() for k, _, v in (l.partition(":") for l in lines[1:])}
    return (int(lines[0].split()[1]) if lines[0] else 0), headers, body


def ask(method, path, body=None, **headers):
    data = body if isinstance(body, bytes) else json.dumps(body).encode() if body is not None else b""
    head = {"Host": HOST, "Connection": "close", **({"Content-Length": str(len(data))} if data else {}),
            **{k.replace("_", "-"): v for k, v in headers.items()}}
    with connect() as s:
        s.sendall((f"{method} {path} HTTP/1.1\r\n" + "".join(f"{k}: {v}\r\n" for k, v in head.items()) + "\r\n").encode() + data)
        return hear(s)


def docker(*a):
    return subprocess.run(["docker", *a], check=True, capture_output=True, text=True).stdout


def strangers():
    for method, path in [("GET", "/api/state"), ("GET", "/api/version"), ("GET", "/api/sync?after=0"), ("POST", "/api/sync"),
                         ("POST", "/api/call"), ("POST", "/api/handoff"), ("POST", "/api/calendar"), ("GET", "/api/devices"), ("POST", "/api/devices/add"), ("POST", "/api/devices/remove"), ("GET", "/js/core.js"), ("GET", "/app.css"),
                         ("GET", "/debug/sharing"), ("POST", "/debug/pair"), ("GET", "/../../etc/passwd"), ("GET", "/devices.json")]:
        status, _, body = ask(method, path, {} if method == "POST" else None)
        # Fly tidies `..` away before asking, and answers for itself.
        check(f"{method} {path} is refused", status in (400, 401, 404) and b"title" not in body, (status, body[:80]))
    status, headers, _ = ask("GET", "/")
    check("the front page sends them to the pairing page", status == 303 and headers.get("location") == "/pair", (status, headers))
    status, headers, _ = ask("GET", "/pair")
    check("which says never to come without HTTPS", status == 200 and "strict-transport-security" in headers, headers)
    check("and lets nothing else's script or frame in", "frame-ancestors 'none'" in headers.get("content-security-policy", ""), headers)
    for made_up in ("cadence_device=x", "cadence_device=", "cadence_device=" + "A" * 43):
        check(f"a made-up cookie is no use ({made_up[:18]}…)", ask("GET", "/api/state", Cookie=made_up)[0] == 401)
    check("nor is saying it comes from this machine", ask("GET", "/api/state", X_Forwarded_For="127.0.0.1", Fly_Client_IP="127.0.0.1")[0] == 401)
    status, _, body = ask("POST", "/pair", {"code": "123456"}, Origin="https://evil.example")
    check("a page elsewhere cannot present a code", status == 403 and b"origin" in body, (status, body))


if remote:
    strangers()
    plain = subprocess.run(["curl", "-s", "-o", "/dev/null", "-w", "%{http_code} %{redirect_url}", f"http://{HOST}/pair"], capture_output=True, text=True).stdout
    check("plain HTTP is sent to HTTPS", plain.startswith("301 https://"), plain)
    print(f"\n{failed} failed" if failed else "\nAll passed")
    sys.exit(1 if failed else 0)

subprocess.run(["docker", "build", "-q", "-f", f"{ROOT}/deploy/Dockerfile", "--target", "fly", "-t", "cadence:fly", ROOT], check=True, stdout=subprocess.DEVNULL)
subprocess.run(["docker", "rm", "-fv", NAME], capture_output=True)
docker("run", "-d", "--name", NAME, "--memory", "256m", "-p", f"127.0.0.1:{PORT}:8790", "-e", f"CADENCE_ADDRESS={ADDRESS}", "cadence:fly")
inside = lambda *a: docker("exec", NAME, "cadence", *a)
memory = lambda: int(docker("exec", NAME, "sh", "-c", "grep VmRSS /proc/$(pidof cadence)/status").split()[1]) // 1024
try:
    for _ in range(50):
        try:
            if ask("GET", "/pair")[0] == 200: break
        except OSError: pass
        time.sleep(0.2)
    inside("task", "add", "A private title today")
    strangers()

    offer = json.loads(inside("device", "add", "--json"))
    check("the link a device is given is the public one", offer["links"] == [f"{ADDRESS}/pair#{offer['secret']}"], offer)
    for guess in range(8):
        ask("POST", "/pair", {"code": f"{(int(offer['digits']) + 1 + guess) % 1000000:06d}"}, Origin=ADDRESS)
    check("five wrong guesses end the digits", ask("POST", "/pair", {"code": offer["digits"]}, Origin=ADDRESS)[0] == 403)
    status, headers, body = ask("POST", "/pair", {"code": offer["secret"], "name": "Check"}, Origin=ADDRESS)
    cookie = headers.get("set-cookie", "")
    check("and not the link", status == 200, (status, body))
    check("the cookie is for HTTPS, for no script, and for no other site", all(w in cookie for w in ("; Secure", "HttpOnly", "SameSite=Strict")), cookie)
    mine = cookie.split(";")[0]
    for _ in range(20):   # what the shell files is seen within a couple of seconds
        status, _, body = ask("GET", "/api/state", Cookie=mine)
        if b"A private title" in body: break
        time.sleep(0.25)
    check("a device that was added has the tasks", status == 200 and b"A private title" in body, status)
    check("but not for a page elsewhere", ask("POST", "/api/call", {"action": "undo"}, Cookie=mine, Origin="https://evil.example")[0] == 403)
    check("nor for this one without HTTPS", ask("POST", "/api/call", {"action": "undo"}, Cookie=mine, Origin=ADDRESS.replace("https", "http"))[0] == 403)
    status, _, body = ask("POST", "/api/call", {"action": "nothing", "args": {"x": "y" * 3_000_000}}, Cookie=mine, Origin=ADDRESS)
    check("a device may send a lot at once", status == 200, (status, body[:80]))

    others = []
    for index in range(7):
        code = json.loads(inside("device", "add", "--json"))["secret"]
        others.append(ask("POST", "/pair", {"code": code, "name": f"Other {index}"}, Origin=ADDRESS)[1]["set-cookie"].split(";")[0])
    showing = lambda who: json.loads(ask("GET", "/api/state", Cookie=who)[2])["query"]["selection"]
    everybody = [showing(who) for who in [mine, *others]]
    ask("POST", "/api/call", {"action": "setSelection", "args": {"key": "smart.anytime"}}, Cookie=mine, Origin=ADDRESS)
    time.sleep(0.3)
    check("one device going to another list moves nobody else", showing(mine) == "smart.anytime" and [showing(w) for w in others] == everybody[1:], everybody)
    check(f"eight devices at once fit ({memory()} MB)", memory() < 120, memory())

    before = memory()
    def big(_):
        try: return ask("POST", "/api/sync", b"x" * 20_000_000)[0]
        except OSError: return 0
    with concurrent.futures.ThreadPoolExecutor(20) as pool:
        answers = list(pool.map(big, range(20)))
    check(f"twenty strangers with 20 MB each are told no, and none of it is kept ({before} → {memory()} MB)",
          set(answers) == {401} and memory() < before + 40, (answers, memory()))
    with connect() as s:
        try:
            s.sendall(b"GET / HTTP/1.1\r\nX: " + b"a" * 200_000); status = hear(s)[0]
        except OSError: status = 0
    check("a head without an end is cut off", status == 0, status)
    with connect() as s:
        s.sendall(f"POST /pair HTTP/1.1\r\nHost: {HOST}\r\nTransfer-Encoding: chunked\r\n\r\n0\r\n\r\n".encode())
        check("a body in chunks is not taken for none", hear(s)[0] == 0)

    idle = [connect() for _ in range(400)]
    began = time.time()
    status = ask("GET", "/api/state", Cookie=mine)[0]
    took = time.time() - began
    check(f"four hundred who say nothing do not keep a device out ({took:.1f}s)", status == 200 and took < 2, (status, took))
    [s.close() for s in idle]

    listing = json.loads(ask("GET", "/api/devices", Cookie=mine)[2])
    check("a device sees who else is in, and no secret of theirs", len(listing["devices"]) == 8 and "hash" not in json.dumps(listing), listing)
    offer = json.loads(ask("POST", "/api/devices/add", {}, Cookie=mine, Origin=ADDRESS)[2])
    check("it can let in one more", ask("POST", "/pair", {"code": offer["secret"], "name": "Ninth"}, Origin=ADDRESS)[0] == 200)
    ninth = next(d["id"] for d in json.loads(ask("GET", "/api/devices", Cookie=mine)[2])["devices"] if d["name"] == "Ninth")
    ask("POST", "/api/devices/remove", {"id": ninth}, Cookie=mine, Origin="https://evil.example")
    check("but a page elsewhere cannot use it to put one out", len(json.loads(ask("GET", "/api/devices", Cookie=mine)[2])["devices"]) == 9)
    ask("POST", "/api/devices/remove", {"id": ninth}, Cookie=mine, Origin=ADDRESS)
    check("and it can", len(json.loads(ask("GET", "/api/devices", Cookie=mine)[2])["devices"]) == 8)

    noon = int(time.time()) // 86400 * 86400 + 72000 - 978307200   # as Swift writes a date
    meeting = [{"title": "Standup <b>x</b>", "start": noon, "end": noon + 1800, "isAllDay": False, "color": "#FF0000"}]
    busy = lambda who: [e["title"] for e in json.loads(ask("GET", "/api/state", Cookie=who)[2])["calendar"]["busy"]]
    check("a Mac's meetings are taken in", ask("POST", "/api/calendar", meeting, Cookie=mine, Origin=ADDRESS)[0] == 200)
    time.sleep(0.4)
    check("and are on the other devices", busy(others[0]) == ["Standup <b>x</b>"], busy(others[0]))
    check("which are not told to look for a permission", json.loads(ask("GET", "/api/state", Cookie=mine)[2])["calendar"]["access"] == "none")

    device = next(d["id"] for d in json.loads(inside("device", "list", "--json"))["devices"] if d["name"] == "Check")
    inside("device", "remove", device)
    check("a removed device is out at once", ask("GET", "/api/state", Cookie=mine)[0] == 401)
    time.sleep(0.4)
    check("and its meetings with it", busy(others[0]) == [], busy(others[0]))
    check("and is told so even with much to say", ask("POST", "/api/sync", b"x" * 3_000_000, Cookie=mine)[0] == 401)
    check("it never fell over", docker("inspect", "-f", "{{.RestartCount}} {{.State.Running}}", NAME).strip() == "0 true")
finally:
    subprocess.run(["docker", "rm", "-fv", NAME], capture_output=True)
print(f"\n{failed} failed" if failed else "\nAll passed")
sys.exit(1 if failed else 0)
