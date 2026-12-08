#!/usr/bin/env python3
"""Minimal kubectl port-forward client (SPDY/3.1 tunneled in a WebSocket).

usage: wspf.py URL TOKEN PORT PAYLOAD [CONNECTIONS]
Opens CONNECTIONS (default 1) forwarded connections on one session, one after
the other, each: error stream + data stream, sends PAYLOAD and a FIN, reads
until the server's FIN. Prints JSON: {"replies": n, "data": [...], "errors": [...]}.
Header blocks use zlib with the SPDY/3 dictionary, and the server's replies are
decompressed with it (so a malformed reply fails here as it would in kubectl).
"""
import base64, json, os, socket, ssl, struct, sys, urllib.parse, zlib

DICT = bytes.fromhex(open(os.path.join(os.path.dirname(os.path.abspath(__file__)), "spdy-dict.hex")).read().strip())
url, token, port = sys.argv[1], sys.argv[2], sys.argv[3]
payload = sys.argv[4].encode().decode("unicode_escape").encode("latin-1")  # \r\n escapes allowed
conns = int(sys.argv[5]) if len(sys.argv) > 5 else 1
u = urllib.parse.urlparse(url)
s = socket.create_connection((u.hostname, u.port), timeout=10)
if u.scheme == "https":
    ctx = ssl.create_default_context(); ctx.check_hostname = False; ctx.verify_mode = ssl.CERT_NONE
    s = ctx.wrap_socket(s, server_hostname=u.hostname)
key = base64.b64encode(os.urandom(16)).decode()
s.sendall((f"GET {u.path} HTTP/1.1\r\nHost: {u.netloc}\r\nAuthorization: Bearer {token}\r\n"
           f"Upgrade: websocket\r\nConnection: Upgrade\r\nSec-WebSocket-Key: {key}\r\n"
           f"Sec-WebSocket-Version: 13\r\nSec-WebSocket-Protocol: SPDY/3.1+portforward.k8s.io\r\n\r\n").encode())
buf = b""
while b"\r\n\r\n" not in buf:
    d = s.recv(4096)
    if not d:
        break
    buf += d
head, _, buf = buf.partition(b"\r\n\r\n")
first = head.decode(errors="replace").split("\r\n")[0]
if " 101 " not in first:
    print(json.dumps({"http": first, "body": buf.decode(errors="replace")})); sys.exit(0)

comp = zlib.compressobj(zdict=DICT)
decomp = zlib.decompressobj(zdict=DICT)

def ws_send(p):
    m = os.urandom(4); n = len(p)
    h = bytes([0x82]) + (bytes([0x80 | n]) if n < 126 else bytes([0x80 | 126]) + struct.pack(">H", n))
    s.sendall(h + m + bytes(b ^ m[i % 4] for i, b in enumerate(p)))

def headers(pairs):
    raw = struct.pack(">I", len(pairs))
    for k, v in pairs:
        raw += struct.pack(">I", len(k)) + k.encode() + struct.pack(">I", len(v)) + v.encode()
    return comp.compress(raw) + comp.flush(zlib.Z_SYNC_FLUSH)

def syn(sid, pairs):
    p = struct.pack(">II", sid, 0) + b"\x00\x00" + headers(pairs)
    return struct.pack(">HHI", 0x8003, 1, len(p)) + p

def data(sid, p, fin):
    return struct.pack(">I", sid) + struct.pack(">I", (1 if fin else 0) << 24 | len(p)) + p

wsbuf = b""
def ws_recv():
    global wsbuf, buf
    def need(n):
        global buf
        while len(buf) < n:
            d = s.recv(65536)
            if not d:
                raise EOFError
            buf += d
        r, buf = buf[:n], buf[n:]
        return r
    while True:
        b0, b1 = need(2)
        n = b1 & 127
        if n == 126: n = struct.unpack(">H", need(2))[0]
        elif n == 127: n = struct.unpack(">Q", need(8))[0]
        p = need(n)
        if b0 & 15 == 8: raise EOFError
        if b0 & 15 == 2: return p

spdy = b""
def frame():
    global spdy
    while len(spdy) < 8 or len(spdy) < 8 + (struct.unpack(">I", spdy[4:8])[0] & 0xffffff):
        spdy += ws_recv()
    n = struct.unpack(">I", spdy[4:8])[0] & 0xffffff
    f, spdy = spdy[:8 + n], spdy[8 + n:]
    return f

replies, out, errs = 0, [], []
try:
    for c in range(conns):
        e, d = 1 + 4 * c, 3 + 4 * c
        ws_send(syn(e, [("streamtype", "error"), ("port", port), ("requestid", str(c))]))
        ws_send(data(e, b"", True))
        ws_send(syn(d, [("streamtype", "data"), ("port", port), ("requestid", str(c))]))
        ws_send(data(d, payload, True))
        got, errtxt, fins = b"", b"", set()
        while fins != {e, d}:
            f = frame()
            if f[0] & 0x80:
                typ = struct.unpack(">H", f[2:4])[0]
                if typ == 2:
                    blk = decomp.decompress(f[12:])
                    assert struct.unpack(">I", blk[:4])[0] == 0, blk
                    replies += 1
                continue
            sid = struct.unpack(">I", f[:4])[0]; fl = f[4]
            if sid == d: got += f[8:]
            if sid == e: errtxt += f[8:]
            if fl & 1: fins.add(sid)
        out.append(got.decode(errors="replace")); errs.append(errtxt.decode(errors="replace"))
except (EOFError, socket.timeout) as x:
    errs.append("client: " + type(x).__name__)
print(json.dumps({"replies": replies, "data": out, "errors": errs}))
