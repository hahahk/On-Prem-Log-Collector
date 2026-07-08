#!/usr/bin/env bash
# =============================================================================
#  install_nginx.sh — Install Nginx + libnginx-mod-stream on Ubuntu
#  with a custom nginx.conf (http + stream proxy)
#
#  Usage:
#    sudo bash install_nginx.sh [OPTIONS]
#
#  Options:
#    -r, --real-ip <CIDR>   Trusted IP/CIDR for set_real_ip_from  (default: 127.0.0.1)
#    -h, --help             Show this help message
#
#  Examples:
#    sudo bash install_nginx.sh
#    sudo bash install_nginx.sh --real-ip 10.0.0.0/8
# =============================================================================

set -euo pipefail

# ── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

# ── Defaults ──────────────────────────────────────────────────────────────────
REAL_IP="127.0.0.1"

# ── Parse arguments ───────────────────────────────────────────────────────────
usage() {
  cat <<EOF
${BOLD}Usage:${NC} sudo bash $(basename "$0") [OPTIONS]

Install Nginx + libnginx-mod-stream on Ubuntu with a custom nginx.conf.

${BOLD}Options:${NC}
  -r, --real-ip <IP/CIDR>   Trusted proxy IP for set_real_ip_from  (default: ${REAL_IP})
  -h, --help                Show this help message

${BOLD}Examples:${NC}
  sudo bash $(basename "$0")
  sudo bash $(basename "$0") --real-ip 10.0.0.0/8
EOF
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    -r|--real-ip) REAL_IP="$2"; shift 2 ;;
    -h|--help)    usage ;;
    *) error "Unknown option: $1\nRun with --help for usage." ;;
  esac
done

# ── Require root ──────────────────────────────────────────────────────────────
[[ "$EUID" -ne 0 ]] && error "Please run as root or with sudo."

# ── Check OS ──────────────────────────────────────────────────────────────────
if [[ ! -f /etc/os-release ]]; then
  error "/etc/os-release not found — this script supports Ubuntu only."
fi
source /etc/os-release
[[ "$ID" != "ubuntu" ]] && error "This script supports Ubuntu only (detected: $ID)."

# ─────────────────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}════════════════════════════════════════════════════${NC}"
echo -e "${BOLD}  Nginx Installer for Ubuntu${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}"
info "OS            : $PRETTY_NAME"
info "set_real_ip_from : ${REAL_IP}"
echo -e "${BOLD}────────────────────────────────────────────────────${NC}\n"

# ── 1. Update package index ───────────────────────────────────────────────────
info "Updating package index..."
apt-get update -qq

# ── 2. Install Nginx + stream module ─────────────────────────────────────────
info "Installing nginx and libnginx-mod-stream..."
apt-get install -y -qq nginx libnginx-mod-stream
success "nginx and libnginx-mod-stream installed."

# ── 3. Backup existing nginx.conf ────────────────────────────────────────────
NGINX_CONF="/etc/nginx/nginx.conf"
if [[ -f "$NGINX_CONF" ]]; then
  cp "$NGINX_CONF" "${NGINX_CONF}.bak.$(date +%Y%m%d%H%M%S)"
  warn "Existing nginx.conf backed up → ${NGINX_CONF}.bak.*"
fi

# ── 4. Write nginx.conf ───────────────────────────────────────────────────────
info "Writing ${NGINX_CONF}..."

cat > "$NGINX_CONF" <<NGINXCONF
load_module /usr/lib/nginx/modules/ngx_stream_module.so;

user www-data;
worker_processes auto;

error_log /var/log/nginx/error.log notice;
pid /var/run/nginx.pid;


events {
    worker_connections 1024;
}


http {
    include       /etc/nginx/mime.types;
    default_type  application/octet-stream;

    log_format main '\$remote_addr - \$remote_user [\$time_local] "\$request" '
                    '\$status \$body_bytes_sent "\$http_referer" '
                    '"\$http_user_agent" "\$http_x_forwarded_for"';

    access_log /var/log/nginx/access.log main;

    sendfile        on;
    #tcp_nopush     on;

    keepalive_timeout 65;

    #gzip  on;

    include /etc/nginx/conf.d/*.conf;

    real_ip_header X-Forwarded-For;
    set_real_ip_from ${REAL_IP};
}

stream {
    upstream forward-logs {
        server telemetry-tasco-manager.azurites.io:1514;
    }
    upstream master-node {
        server telemetry-tasco-manager.azurites.io:1515;
    }

    server {
        listen 1514;
        proxy_pass forward-logs;
    }
    server {
        listen 1515;
        proxy_pass master-node;
    }
}
NGINXCONF

success "${NGINX_CONF} written successfully."

# ── 5. Test nginx configuration ───────────────────────────────────────────────
info "Testing nginx configuration..."
if nginx -t 2>&1; then
  success "nginx configuration test passed."
else
  error "nginx configuration test failed. Please check ${NGINX_CONF}."
fi

# ── 6. Enable & restart Nginx service ────────────────────────────────────────
info "Enabling and restarting nginx service..."
systemctl enable nginx
systemctl restart nginx
success "nginx service is running."

# ── 7. Verify ─────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Verifying installation..."

NGINX_VER=$(nginx -v 2>&1 || echo "not found")
echo -e "  ${GREEN}▸${NC} ${NGINX_VER}"

info "Service status:"
systemctl is-active --quiet nginx \
  && echo -e "  ${GREEN}▸${NC} nginx is active (running)" \
  || echo -e "  ${RED}▸${NC} nginx is NOT running"

info "Listening ports:"
ss -tlnp | grep nginx | awk '{print "  ▸ " $4}' || true

echo -e "\n${GREEN}${BOLD}✔  Nginx installation complete!${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}\n"

info "Active nginx.conf:"
cat "$NGINX_CONF"
echo ""
