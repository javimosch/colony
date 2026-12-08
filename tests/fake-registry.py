#!/usr/bin/env python3
"""A tiny OCI registry for tests/oci.sh: bearer-token auth, an image index
(amd64 + arm64), two gzip layers with a whiteout and an opaque directory, a
tag whose layer does not match its digest, and /stats (blob GET counts).
Private repo priv/app: its token needs the login u1:p1. With "basic" as the
second argument the registry asks for Basic auth (u1:p1) on everything."""
import gzip, hashlib, http.server, io, json, sys, tarfile, time
import base64
PORT = int(sys.argv[1]); TOKEN = "tok-123"; PTOKEN = "tok-priv"; blobs = {}; hits = {}
BASIC = len(sys.argv) > 2 and sys.argv[2] == "basic"
LOGIN = "Basic " + base64.b64encode(b"u1:p1").decode()

def add(data):
    d = "sha256:" + hashlib.sha256(data).hexdigest(); blobs[d] = data; return d

def layer(entries):
    raw = io.BytesIO()
    with tarfile.open(fileobj=raw, mode="w") as t:
        for name, kind, val in entries:
            ti = tarfile.TarInfo(name); ti.mtime = int(time.time())
            if kind == "dir": ti.type = tarfile.DIRTYPE; ti.mode = 0o755; t.addfile(ti)
            elif kind == "sym": ti.type = tarfile.SYMTYPE; ti.linkname = val; t.addfile(ti)
            else: b = val.encode(); ti.size = len(b); ti.mode = 0o644; t.addfile(ti, io.BytesIO(b))
    return gzip.compress(raw.getvalue())

l1 = layer([("bin", "dir", ""), ("bin/sh", "sym", "/.colony/bin/busybox"), ("bin/cat", "sym", "/.colony/bin/busybox"),
            ("bin/ls", "sym", "/.colony/bin/busybox"), ("bin/echo", "sym", "/.colony/bin/busybox"), ("bin/pwd", "sym", "/.colony/bin/busybox"), ("bin/sleep", "sym", "/.colony/bin/busybox"), ("bin/sync", "sym", "/.colony/bin/busybox"), ("bin/mkdir", "sym", "/.colony/bin/busybox"),
            ("etc", "dir", ""), ("etc/greeting", "file", "base\n"), ("data", "dir", ""), ("data/old.txt", "file", "old\n"),
            ("gone.txt", "file", "gone\n")])
l2 = layer([("etc/greeting", "file", "top\n"), (".wh.gone.txt", "file", ""), ("data/.wh..wh..opq", "file", ""), ("data/new.txt", "file", "new\n")])
cfg = add(json.dumps({"architecture": "amd64", "os": "linux", "config": {"Entrypoint": ["/bin/sh", "-c"],
      "Cmd": ["cat /etc/greeting; ls /data; ls /; echo ENV=$GREET; echo WD=$(pwd)"], "Env": ["PATH=/bin", "GREET=from-image"], "WorkingDir": "/data"}}).encode())
def manifest(layers):
    return json.dumps({"schemaVersion": 2, "mediaType": "application/vnd.oci.image.manifest.v1+json",
        "config": {"mediaType": "application/vnd.oci.image.config.v1+json", "digest": cfg, "size": len(blobs[cfg])},
        "layers": [{"mediaType": "application/vnd.oci.image.layer.v1.tar+gzip", "digest": add(l), "size": len(l)} for l in layers]}).encode()
good = manifest([l1, l2]); gd = add(good)
index = json.dumps({"schemaVersion": 2, "mediaType": "application/vnd.oci.image.index.v1+json", "manifests": [
    {"digest": "sha256:" + "0" * 64, "platform": {"os": "linux", "architecture": "arm64"}},
    {"digest": gd, "platform": {"os": "linux", "architecture": "amd64"}}]}).encode()
bad = json.loads(manifest([l1])); bad["layers"][0]["digest"] = "sha256:" + "1" * 64; bad = json.dumps(bad).encode()
blobs["sha256:" + "1" * 64] = l1  # served, but it is not what its digest says
tags = {"v1": index, "bad": bad}

class H(http.server.BaseHTTPRequestHandler):
    def send(self, code, body=b"", ctype="application/json", extra=None):
        self.send_response(code); self.send_header("Content-Type", ctype); self.send_header("Content-Length", str(len(body)))
        for k, v in (extra or {}).items(): self.send_header(k, v)
        self.end_headers(); self.wfile.write(body)
    def do_GET(self):
        p = self.path
        if p == "/stats": return self.send(200, json.dumps(hits).encode())
        auth = self.headers.get("Authorization")
        if BASIC:
            if auth != LOGIN: return self.send(401, b"{}", extra={"WWW-Authenticate": 'Basic realm="fake"'})
        else:
            if p.startswith("/token"):
                if "priv/" in p:
                    if auth != LOGIN: return self.send(401, b"{}")
                    return self.send(200, json.dumps({"token": PTOKEN}).encode())
                return self.send(200, json.dumps({"token": TOKEN}).encode())
            want = "Bearer " + (PTOKEN if p.startswith("/v2/priv/") else TOKEN)
            if p == "/v2/": want = auth if auth in ("Bearer " + TOKEN, "Bearer " + PTOKEN) else "Bearer " + TOKEN
            if auth != want:
                return self.send(401, b"{}", extra={"WWW-Authenticate": 'Bearer realm="http://127.0.0.1:%d/token",service="fake"' % PORT})
        if p == "/v2/": return self.send(200, b"{}")
        parts = p.split("/")  # /v2/test/app/{manifests,blobs}/ref
        kind, ref = parts[-2], parts[-1]
        if kind == "manifests":
            body = tags.get(ref) or blobs.get(ref)
            if body is None: return self.send(404)
            mt = json.loads(body).get("mediaType", "application/vnd.oci.image.manifest.v1+json")
            return self.send(200, body, mt)
        if kind == "blobs" and ref in blobs:
            hits[ref] = hits.get(ref, 0) + 1
            return self.send(200, blobs[ref], "application/octet-stream")
        self.send(404)
    def log_message(self, *a): pass
http.server.ThreadingHTTPServer(("127.0.0.1", PORT), H).serve_forever()
