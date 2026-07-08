#!/usr/bin/env bash
# =============================================================================
#  setup_firewall.sh — Configure UFW firewall + NAT port forwarding on Ubuntu
#
#  What this script does:
#    1. Allow required ports via UFW (22, 514, 1514, 1515, 20514)
#    2. Inject NAT PREROUTING rules into /etc/ufw/before.rules
#       - Redirect TCP/UDP port 514 → 20514 (external)
#       - Redirect TCP/UDP port 514 → 20514 (loopback)
#    3. Enable UFW + systemctl enable ufw
#    4. Reload UFW and verify iptables NAT rules
#
#  Usage:
#    sudo bash setup_firewall.sh
# =============================================================================

set -euo pipefail

# ── Colors ───────────────────────────────────────────────────────────────────
RED='\033[0;31m'; GREEN='\033[0;32m'; YELLOW='\033[1;33m'
CYAN='\033[0;36m'; BOLD='\033[1m'; NC='\033[0m'

info()    { echo -e "${CYAN}[INFO]${NC}  $*"; }
success() { echo -e "${GREEN}[OK]${NC}    $*"; }
warn()    { echo -e "${YELLOW}[WARN]${NC}  $*"; }
error()   { echo -e "${RED}[ERROR]${NC} $*" >&2; exit 1; }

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
echo -e "${BOLD}  UFW Firewall & NAT Setup for Ubuntu${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}"
info "OS : $PRETTY_NAME"
echo -e "${BOLD}────────────────────────────────────────────────────${NC}\n"

# ── 1. Install UFW if missing ─────────────────────────────────────────────────
if ! command -v ufw &>/dev/null; then
  info "UFW not found — installing..."
  apt-get update -qq
  apt-get install -y -qq ufw
  success "UFW installed."
else
  info "UFW is already installed."
fi

# ── 2. Current UFW status ─────────────────────────────────────────────────────
info "Current UFW status:"
ufw status || true

# ── 3. Allow required ports ───────────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Configuring UFW rules..."

declare -A RULES=(
  ["22/tcp"]="SSH"
  ["514/udp"]="Syslog UDP"
  ["514/tcp"]="Syslog TCP"
  ["20514/tcp"]="Syslog redirect TCP"
  ["20514/udp"]="Syslog redirect UDP"
  ["1514/tcp"]="Wazuh agent TCP"
  ["1515/tcp"]="Wazuh enrollment TCP"
)

for PORT_PROTO in "22/tcp" "514/udp" "514/tcp" "20514/tcp" "20514/udp" "1514/tcp" "1515/tcp"; do
  info "Allowing ${PORT_PROTO} (${RULES[$PORT_PROTO]})..."
  ufw allow "$PORT_PROTO"
done

success "All UFW rules applied."

# ── 4. Inject NAT rules into /etc/ufw/before.rules ───────────────────────────
BEFORE_RULES="/etc/ufw/before.rules"
NAT_MARKER="# --- NAT port forwarding: 514 -> 20514 ---"

echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Checking NAT rules in ${BEFORE_RULES}..."

if grep -qF "$NAT_MARKER" "$BEFORE_RULES"; then
  warn "NAT rules already present in ${BEFORE_RULES} — skipping injection."
else
  info "Backing up ${BEFORE_RULES}..."
  cp "$BEFORE_RULES" "${BEFORE_RULES}.bak.$(date +%Y%m%d%H%M%S)"
  success "Backup saved → ${BEFORE_RULES}.bak.*"

  info "Injecting NAT rules at the top of ${BEFORE_RULES}..."

  # Prepend NAT block before existing content
  NAT_BLOCK="${NAT_MARKER}
*nat
:PREROUTING ACCEPT [0:0]
-A PREROUTING -p tcp --dport 514 -j REDIRECT --to-port 20514
-A PREROUTING -p udp --dport 514 -j REDIRECT --to-port 20514
-A OUTPUT -o lo -p udp --dport 514 -j REDIRECT --to-port 20514
-A OUTPUT -o lo -p tcp --dport 514 -j REDIRECT --to-port 20514
COMMIT

"

  # Write NAT block + original content into a temp file, then replace
  TMPFILE=$(mktemp)
  echo "$NAT_BLOCK" > "$TMPFILE"
  cat "$BEFORE_RULES" >> "$TMPFILE"
  mv "$TMPFILE" "$BEFORE_RULES"

  success "NAT rules injected into ${BEFORE_RULES}."
fi

# ── 5. Enable UFW ─────────────────────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Enabling UFW..."
ufw --force enable
success "UFW enabled."

info "Enabling UFW service on boot..."
systemctl enable ufw
success "UFW service enabled on boot."

# ── 6. Reload UFW to apply NAT rules ─────────────────────────────────────────
info "Reloading UFW..."
ufw reload
success "UFW reloaded."

# ── 7. Verify ─────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Final UFW status:"
ufw status verbose

echo ""
info "NAT iptables rules (nat table):"
iptables -t nat -L --line-numbers -v

echo -e "\n${GREEN}${BOLD}✔  Firewall & NAT setup complete!${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}\n"

info "Port forwarding summary:"
echo -e "  ${GREEN}▸${NC} TCP/UDP 514 (external)  →  20514"
echo -e "  ${GREEN}▸${NC} TCP/UDP 514 (loopback)  →  20514"
echo -e "  ${GREEN}▸${NC} Nginx stream proxy: 21514 → telemetry-rcl-manager.azurites.io:1514"
echo -e "  ${GREEN}▸${NC} Nginx stream proxy: 21515 → telemetry-rcl-manager.azurites.io:1515"
echo ""
