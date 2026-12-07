# answers every HTTP request with the instance hostname; listens on $PORT
import http.server, os, socket
class H(http.server.BaseHTTPRequestHandler):
    def do_GET(self):
        b = (socket.gethostname() + "\n").encode()
        self.send_response(200); self.send_header("Content-Length", str(len(b))); self.end_headers(); self.wfile.write(b)
    def log_message(self, *a): pass
http.server.HTTPServer(("127.0.0.1", int(os.environ["PORT"])), H).serve_forever()
