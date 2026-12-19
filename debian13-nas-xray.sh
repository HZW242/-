#!/usr/bin/env bash
# Debian 13 VPS: 1Panel + OpenList/Aria2 + qBittorrent + 3x-ui/Xray-core.
# Run on a new Debian 13 VPS: sudo bash debian13-nas-xray.sh
# The first step prepares Compose; the second is 1Panel's interactive setup.
# Import the generated Compose through 1Panel for full GUI lifecycle management.
set -Eeuo pipefail
umask 077
trap 'echo "Stopped on line $LINENO. Inspect the error; existing data is not removed." >&2' ERR

if [[ ${EUID} -ne 0 ]]; then
  echo 'Run this script as root.' >&2
  exit 1
fi
. /etc/os-release
if [[ ${ID:-} != debian || ${VERSION_ID:-} != 13 ]]; then
  echo 'This script is intended for Debian 13 (trixie).' >&2
  exit 1
fi

BASE=/opt/vps-nas
if [[ -e $BASE || -e /opt/vps-stack ]]; then
  echo 'An existing VPS stack was found. No files were overwritten.' >&2
  echo 'Stop here and plan a migration rather than replacing existing data.' >&2
  exit 1
fi

apt-get update
apt-get install -y ca-certificates curl iproute2

if ! docker compose version >/dev/null 2>&1; then
  install -m 0755 -d /etc/apt/keyrings
  curl -fsSL https://download.docker.com/linux/debian/gpg -o /etc/apt/keyrings/docker.asc
  chmod a+r /etc/apt/keyrings/docker.asc
  cat > /etc/apt/sources.list.d/docker.sources <<EOF
Types: deb
URIs: https://download.docker.com/linux/debian
Suites: trixie
Components: stable
Architectures: $(dpkg --print-architecture)
Signed-By: /etc/apt/keyrings/docker.asc
EOF
  apt-get update
  apt-get install -y docker-ce docker-ce-cli containerd.io docker-buildx-plugin docker-compose-plugin
fi
systemctl enable --now docker

# Check the desired TCP ports before preparation. Do not stop other services.
for port in 8443 2053 5244 6881 8080; do
  if ss -H -ltn "sport = :$port" | grep -q .; then
    echo "TCP port $port is in use; resolve the conflict first." >&2
    exit 1
  fi
done
if ss -H -lun 'sport = :6881' | grep -q .; then
  echo 'UDP port 6881 is in use; resolve the conflict first.' >&2
  exit 1
fi

install -d -m 0700 "$BASE"
install -d -m 0750 -o 1001 -g 1001 \
  "$BASE/openlist" "$BASE/qbittorrent" "$BASE/qbit-temp" "$BASE/downloads"
install -d -m 0700 "$BASE/xui-db" "$BASE/xui-certs"

# Absolute bind-mount paths work if 1Panel imports the YAML into another folder.
cat > "$BASE/docker-compose.yml" <<'YAML'
services:
  openlist:
    image: openlistteam/openlist:latest-aria2
    container_name: vps-openlist
    user: '1001:1001'
    environment:
      TZ: Asia/Shanghai
      UMASK: '022'
      RUN_ARIA2: 'true'
    volumes:
      - /opt/vps-nas/openlist:/opt/openlist/data
      - /opt/vps-nas/qbit-temp:/opt/openlist/data/temp/qBittorrent
      - /opt/vps-nas/downloads:/downloads
    ports:
      - '127.0.0.1:5244:5244'
    networks:
      - download-net
    restart: unless-stopped
    logging:
      driver: json-file
      options:
        max-size: '10m'
        max-file: '3'

  qbittorrent:
    image: lscr.io/linuxserver/qbittorrent:latest
    container_name: vps-qbittorrent
    environment:
      PUID: '1001'
      PGID: '1001'
      TZ: Asia/Shanghai
      WEBUI_PORT: '8080'
      TORRENTING_PORT: '6881'
    volumes:
      - /opt/vps-nas/qbittorrent:/config
      - /opt/vps-nas/qbit-temp:/opt/openlist/data/temp/qBittorrent
      - /opt/vps-nas/downloads:/downloads
    ports:
      - '127.0.0.1:8080:8080'
      - '0.0.0.0:6881:6881/tcp'
      - '0.0.0.0:6881:6881/udp'
    networks:
      - download-net
    stop_grace_period: 30s
    restart: unless-stopped
    logging:
      driver: json-file
      options:
        max-size: '10m'
        max-file: '3'

  xray-panel:
    image: ghcr.io/mhsanaei/3x-ui:latest
    container_name: vps-xray-panel
    environment:
      TZ: Asia/Shanghai
      XUI_PORT: '2053'
      # No NET_ADMIN/NET_RAW: private personal deployment, not per-IP enforcement.
      XUI_ENABLE_FAIL2BAN: 'false'
    volumes:
      - /opt/vps-nas/xui-db:/etc/x-ui
      - /opt/vps-nas/xui-certs:/root/cert
    ports:
      - '127.0.0.1:2053:2053/tcp'
      # Reserve TCP 80 and 443 on the host for a future HTTPS file website.
      - '0.0.0.0:8443:8443/tcp'
    networks:
      - proxy-net
    restart: unless-stopped
    logging:
      driver: json-file
      options:
        max-size: '10m'
        max-file: '3'

networks:
  download-net:
    name: vps-nas-download-net
    driver: bridge
  proxy-net:
    name: vps-nas-proxy-net
    driver: bridge
YAML

docker compose -f "$BASE/docker-compose.yml" config --quiet

echo "Compose prepared: $BASE/docker-compose.yml"
echo 'It has NOT been started; import it in 1Panel so 1Panel owns the Compose project.'

if ! command -v 1pctl >/dev/null 2>&1; then
  echo 'Keep your VPS provider firewall closed to all management ports (including the 1Panel port).'
  echo '1Panel is an administrator-level service. The next step downloads its official interactive installer.'
  read -r -p 'Install 1Panel now? [y/N] ' answer
  if [[ $answer =~ ^[Yy]$ ]]; then
    curl -fsSL https://resource.fit2cloud.com/1panel/package/v2/quick_start.sh -o "$BASE/install-1panel.sh"
    echo 'Review the installer at /opt/vps-nas/install-1panel.sh if desired.'
    echo 'Choose an unused management port, for example 18080. Keep it blocked at the provider firewall.'
    bash "$BASE/install-1panel.sh"
  else
    echo '1Panel not installed. You can install it later using the official documentation.'
  fi
else
  echo 'Existing 1Panel installation detected; keeping it unchanged.'
fi

cat <<'EOF'

NEXT STEPS
1. Get 1Panel connection details on the VPS: 1pctl user-info
2. On your PC (replace 18080 if a different 1Panel port was selected):
   ssh -N -L 18080:127.0.0.1:18080 -L 5244:127.0.0.1:5244 -L 8080:127.0.0.1:8080 -L 2053:127.0.0.1:2053 root@YOUR_VPS_IP
3. Open 1Panel through this SSH tunnel, including its configured security path.
   If possible, restrict 1Panel's listener to 127.0.0.1 in the security settings.
4. In 1Panel: Containers > Compose > Create > Path selection.
   Choose /opt/vps-nas/docker-compose.yml and click Create.
   Alternatively paste the file into the Compose editor; paths are absolute.
5. After the containers are running:
   OpenList:    http://127.0.0.1:5244
   qBittorrent: http://127.0.0.1:8080
   3x-ui panel: http://127.0.0.1:2053 (plus its configured base path, if any)
   Initial credentials: docker logs vps-openlist / docker logs vps-qbittorrent
   3x-ui settings: docker exec -it vps-xray-panel x-ui setting -show
6. Set strong unique passwords and enable 2FA where supported before use.
7. In 3x-ui, create an authenticated VLESS inbound on port 8443, RAW/TCP,
   security REALITY, xtls-rprx-vision flow, generated keys and short ID.
   Select and verify a compatible TLS 1.3 target/SNI. Export the client link.
8. In OpenList, add a Local storage at mount path /Local with root /downloads.
   This points to /opt/vps-nas/downloads on the VPS, not a cloud drive.
   It allows browser uploads, downloads and local file management.
   Add 115 or other supported cloud storage only if desired.
   Set qBittorrent's default manual download location to /downloads.
   Set the OpenList qBittorrent URL in its settings:
   http://admin:YOUR_NEW_PASSWORD@qbittorrent:8080/
   Aria2 RPC: http://127.0.0.1:6800/jsonrpc (built into OpenList)
   Start offline tasks from inside /Local for permanent VPS storage, or from
   a cloud folder for automatic cloud upload. Test with a small file first.
9. Public ports: TCP 8443 (Xray), SSH, and optionally TCP/UDP 6881 (BT).
   Do not expose 1Panel, 5244, 8080, 2053 or 6800 to the internet.
10. Later, for a public HTTPS file website:
   - Point your domain's A record (and AAAA only if IPv6 works) to the VPS.
   - Install OpenResty in 1Panel App Store; use host ports 80 and 443.
   - Create a reverse-proxy site, using the OpenList backend at
     http://127.0.0.1:5244 if OpenResty uses the host network.
   - If OpenResty uses a Docker bridge instead, attach it persistently to
     vps-nas-download-net and proxy to openlist:5244; do not publish OpenList directly.
   - Obtain an ACME/Let's Encrypt certificate, enable HTTPS/redirect and renewal.
   - Disable anonymous file access unless intentionally sharing public files.
     Keep 1Panel, qBittorrent and 3x-ui admin interfaces off the public web.
   - Allow TCP 80 and 443 in the VPS provider firewall once configured.

All persistent service data is under /opt/vps-nas.
EOF
