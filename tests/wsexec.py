#!/usr/bin/env python3
"""Minimal kubectl-exec (TTY=WxH env: a TTY of that size) WebSocket client (v5.channel.k8s.io) for the tests.

usage: wsexec.py URL TOKEN STDIN_TEXT|- CMD...
Prints a JSON object: {"out": ..., "err": ..., "status": ..., "proto": ...}.
URL is http(s)://host:port/api/v1/namespaces/NS/pods/NAME/exec. STDIN_TEXT
"-" means no stdin; otherwise it is sent, then stdin is closed (v5 close).
"""
import base64, json, os, socket, ssl, struct, sys, urllib.parse

url, token, stdin, cmd = sys.argv[1], sys.argv[2], sys.argv[3], sys.argv[4:]
u = urllib.parse.urlparse(url)
q = [("command", c) for c in cmd] + [("stdout", "true"), ("stderr", "true")]
if stdin != "-":
    q.append(("stdin", "true"))
tty = os.environ.get("TTY", "")  # WxH: ask for a TTY and send this size
if tty:
    q.append(("tty", "true"))
path = u.path + "?" + urllib.parse.urlencode(q)
s = socket.create_connection((u.hostname, u.port), timeout=10)
if u.scheme == "https":
    ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
    s = ctx.wrap_socket(s, server_hostname=u.hostname)
key = base64.b64encode(os.urandom(16)).decode()
s.sendall((f"GET {path} HTTP/1.1\r\nHost: {u.netloc}\r\nAuthorization: Bearer {token}\r\n"
           f"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
           f"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: v5.channel.k8s.io\r\n\r\n").encode())
buf = b""
while b"\r\n\r\n" not in buf:
    d = s.recv(4096)
    if not d:
        break
    buf += d
head, _, buf = buf.partition(b"\r\n\r\n")
lines = head.decode(errors="replace").split("\r\n")
if " 101 " not in lines[0]:
    print(json.dumps({"http": lines[0], "body": buf.decode(errors="replace")})); sys.exit(0)
proto = [l.split(":", 1)[1].strip() for l in lines if l.lower().startswith("sec-websocket-protocol:")]

def send(payload):
    m = os.urandom(4)
    n = len(payload)
    h = bytes([0x82]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
    s.sendall(h + m + bytes(b ^ m[i % 4] for i, b in enumerate(payload)))

if tty:
    w, h = tty.split("x")
    send(b"\x04" + json.dumps({"Width": int(w), "Height": int(h)}).encode())
if stdin != "-":
    send(b"\x00" + stdin.encode().decode("unicode_escape").encode("latin-1"))  # \n escapes allowed
    send(b"\xff\x00")

def need(n):
    global buf
    while len(buf) < n:
        d = s.recv(65536)
        if not d:
            raise EOFError
        buf += d
    r, buf = buf[:n], buf[n:]
    return r

out, err, status = b"", b"", None
try:
    while True:
        b0, b1 = need(2)
        n = b1 & 127
        if n == 126:
            n = struct.unpack(">H", need(2))[0]
        elif n == 127:
            n = struct.unpack(">Q", need(8))[0]
        p = need(n)
        op = b0 & 15
        if op == 8:
            break
        if op != 2 or not p:
            continue
        ch, data = p[0], p[1:]
        if ch == 1: out += data
        elif ch == 2: err += data
        elif ch == 3: status = json.loads(data)
except (EOFError, socket.timeout):
    pass
print(json.dumps({"out": out.decode(errors="replace"), "err": err.decode(errors="replace"), "status": status, "proto": proto[0] if proto else ""}))
