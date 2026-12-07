#!/bin/sh
# nginx-root.sh NGINX_DEB OUTDIR: a guest root for nginx from Ubuntu's
# nginx-core .deb (check its SHA-256 against apt first): the binary, the host
# libraries it links (copied, so host and guest must be the same distro
# release), users, a page, and /etc/nginx.conf listening on port 80.
# Then: guest/mkguest.sh BUSYBOX nginx-initrd.gz OUTDIR
set -eu
R=$2
mkdir -p "$R/usr/sbin" "$R/etc" "$R/www" "$R/x"
dpkg-deb -x "$1" "$R/x"
cp "$R/x/usr/sbin/nginx" "$R/usr/sbin/nginx"
for l in $(ldd "$R/usr/sbin/nginx" | awk '/=>/{print $3} /^\t\/.*ld-linux/{print $1}'); do
  mkdir -p "$R$(dirname "$l")"; cp -L "$l" "$R$l"
done
mv "$R/x" "$R.deb-unpacked"
printf 'root:x:0:0:root:/root:/bin/sh\nnobody:x:65534:65534:nobody:/:/bin/false\n' > "$R/etc/passwd"
printf 'root:x:0:\nnogroup:x:65534:\n' > "$R/etc/group"
echo '<h1>nginx in a spore VM, run by colony</h1>' > "$R/www/index.html"
cat > "$R/etc/nginx.conf" <<'C'
user nobody nogroup;
worker_processes 1;
pid /tmp/nginx.pid;
error_log stderr warn;
events { worker_connections 256; }
http {
  access_log off;
  # each pooled connection from the guest carries exactly one request
  client_header_timeout 3600s;
  keepalive_timeout 0;
  client_body_temp_path /tmp/body;
  proxy_temp_path /tmp/proxy;
  fastcgi_temp_path /tmp/fcgi;
  uwsgi_temp_path /tmp/uwsgi;
  scgi_temp_path /tmp/scgi;
  server {
    listen 80;
    root /www;
    location /healthz { return 200 "ok\n"; }
  }
}
C
echo "{\"ok\":true,\"root\":\"$R\"}"
