#!/usr/bin/env bash
# =============================================================================
#  install_logstash.sh — Install and configure Logstash 9.x on Ubuntu
#
#  What this script does:
#    1. Add Elastic GPG key and APT repository (9.x)
#    2. Install Logstash 1:9.3.4-1
#    3. Write /etc/logstash/conf.d/RVC_TASCO_Azurites.conf
#    4. Set JVM heap size in /etc/logstash/jvm.options
#    5. Set persistent queue settings in /etc/logstash/logstash.yml
#    6. Enable and start Logstash service
#
#  Usage:
#    sudo bash install_logstash.sh [OPTIONS]
#
#  Options:
#    --syslog-port  <PORT>    Logstash syslog input port     (default: 20514)
#    --output-url   <URL>     HTTP output endpoint URL        (default: https://syslog-tasco.azurites.io)
#    --jvm-mem      <SIZE>    JVM heap size (Xms and Xmx)    (default: 8g)
#    --queue-size   <SIZE>    Persistent queue max bytes      (default: 120gb)
#    --logstash-ver <VER>     Logstash package version        (default: 1:9.3.4-1)
#    -h, --help               Show this help message
#
#  Examples:
#    sudo bash install_logstash.sh
#    sudo bash install_logstash.sh --jvm-mem 4g --queue-size 60gb
#    sudo bash install_logstash.sh --output-url https://custom.endpoint.io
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
SYSLOG_PORT="20514"
OUTPUT_URL="https://syslog-tasco.azurites.io"
JVM_MEM="4g"
QUEUE_SIZE="120gb"
LOGSTASH_VER="1:9.3.4-1"

# ── Parse arguments ───────────────────────────────────────────────────────────
usage() {
  cat <<EOF
${BOLD}Usage:${NC} sudo bash $(basename "$0") [OPTIONS]

Install and configure Logstash 9.x on Ubuntu.

${BOLD}Options:${NC}
  --syslog-port  <PORT>    Logstash syslog input port     (default: ${SYSLOG_PORT})
  --output-url   <URL>     HTTP output endpoint URL        (default: ${OUTPUT_URL})
  --jvm-mem      <SIZE>    JVM heap size (Xms and Xmx)    (default: ${JVM_MEM})
  --queue-size   <SIZE>    Persistent queue max bytes      (default: ${QUEUE_SIZE})
  --logstash-ver <VER>     Logstash package version        (default: ${LOGSTASH_VER})
  -h, --help               Show this help message

${BOLD}Examples:${NC}
  sudo bash $(basename "$0")
  sudo bash $(basename "$0") --jvm-mem 4g --queue-size 60gb
  sudo bash $(basename "$0") --output-url https://custom.endpoint.io
EOF
  exit 0
}

while [[ $# -gt 0 ]]; do
  case "$1" in
    --syslog-port)  SYSLOG_PORT="$2";  shift 2 ;;
    --output-url)   OUTPUT_URL="$2";   shift 2 ;;
    --jvm-mem)      JVM_MEM="$2";      shift 2 ;;
    --queue-size)   QUEUE_SIZE="$2";   shift 2 ;;
    --logstash-ver) LOGSTASH_VER="$2"; shift 2 ;;
    -h|--help)      usage ;;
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
echo -e "${BOLD}  Logstash Installer for Ubuntu${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}"
info "OS              : $PRETTY_NAME"
info "Logstash ver    : ${LOGSTASH_VER}"
info "Syslog port     : ${SYSLOG_PORT}"
info "Output URL      : ${OUTPUT_URL}"
info "JVM heap        : ${JVM_MEM} (Xms/Xmx)"
info "Queue max bytes : ${QUEUE_SIZE}"
echo -e "${BOLD}────────────────────────────────────────────────────${NC}\n"

# ── 1. Install dependencies ───────────────────────────────────────────────────
info "Installing dependencies..."
apt-get update -qq
apt-get install -y -qq apt-transport-https wget gnupg
success "Dependencies installed."

# ── 2. Add Elastic GPG key ────────────────────────────────────────────────────
info "Adding Elastic GPG key..."
wget -qO - https://artifacts.elastic.co/GPG-KEY-elasticsearch \
  | gpg --dearmor -o /usr/share/keyrings/elastic-keyring.gpg
success "Elastic GPG key added."

# ── 3. Add Elastic APT repository ────────────────────────────────────────────
ELASTIC_LIST="/etc/apt/sources.list.d/elastic-9.x.list"
info "Adding Elastic 9.x APT repository..."
if grep -qF "artifacts.elastic.co/packages/9.x/apt" "$ELASTIC_LIST" 2>/dev/null; then
  warn "Elastic 9.x repository already present — skipping."
else
  echo "deb [signed-by=/usr/share/keyrings/elastic-keyring.gpg] https://artifacts.elastic.co/packages/9.x/apt stable main" \
    | tee -a "$ELASTIC_LIST" > /dev/null
  success "Elastic 9.x repository added."
fi

apt-get update -qq

# ── 4. Show available Logstash versions (informational) ───────────────────────
info "Available Logstash versions in repository:"
apt-cache madison logstash 2>/dev/null | head -5 || warn "Could not retrieve version list."

# ── 5. Install Logstash ───────────────────────────────────────────────────────
info "Installing Logstash ${LOGSTASH_VER}..."
apt-get install -y logstash="${LOGSTASH_VER}"
success "Logstash ${LOGSTASH_VER} installed."

# ── 6. Write Logstash pipeline config ────────────────────────────────────────
LOGSTASH_CONF="/etc/logstash/conf.d/RVC_TASCO_Azurites.conf"
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Writing Logstash pipeline config → ${LOGSTASH_CONF}..."

if [[ -f "$LOGSTASH_CONF" ]]; then
  cp "$LOGSTASH_CONF" "${LOGSTASH_CONF}.bak.$(date +%Y%m%d%H%M%S)"
  warn "Existing config backed up → ${LOGSTASH_CONF}.bak.*"
fi

cat > "$LOGSTASH_CONF" <<EOF
input {
  syslog {
    port => ${SYSLOG_PORT}
  }
}

output {
  http {
    http_method         => "post"
    format              => "json_batch"
    retry_non_idempotent => true
    url                 => "${OUTPUT_URL}"
    message             => "%{message}"
    ssl_enabled         => true
    ssl_verification_mode => none
  }
}
EOF

success "Pipeline config written."

# ── 7. Configure JVM heap size ────────────────────────────────────────────────
JVM_OPTIONS="/etc/logstash/jvm.options"
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Configuring JVM heap size (${JVM_MEM}) in ${JVM_OPTIONS}..."

if [[ -f "$JVM_OPTIONS" ]]; then
  cp "$JVM_OPTIONS" "${JVM_OPTIONS}.bak.$(date +%Y%m%d%H%M%S)"
  warn "Existing jvm.options backed up → ${JVM_OPTIONS}.bak.*"

  # Replace existing -Xms / -Xmx lines
  sed -i "s/^-Xms.*/-Xms${JVM_MEM}/" "$JVM_OPTIONS"
  sed -i "s/^-Xmx.*/-Xmx${JVM_MEM}/" "$JVM_OPTIONS"

  # Append if lines were not found
  grep -q "^-Xms" "$JVM_OPTIONS" || echo "-Xms${JVM_MEM}" >> "$JVM_OPTIONS"
  grep -q "^-Xmx" "$JVM_OPTIONS" || echo "-Xmx${JVM_MEM}" >> "$JVM_OPTIONS"
else
  echo "-Xms${JVM_MEM}" >> "$JVM_OPTIONS"
  echo "-Xmx${JVM_MEM}" >> "$JVM_OPTIONS"
fi

success "JVM heap set to ${JVM_MEM} (Xms/Xmx)."

# ── 8. Configure logstash.yml (persistent queue) ──────────────────────────────
LOGSTASH_YML="/etc/logstash/logstash.yml"
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Configuring persistent queue in ${LOGSTASH_YML}..."

if [[ -f "$LOGSTASH_YML" ]]; then
  cp "$LOGSTASH_YML" "${LOGSTASH_YML}.bak.$(date +%Y%m%d%H%M%S)"
  warn "Existing logstash.yml backed up → ${LOGSTASH_YML}.bak.*"

  # Update or append queue.type
  if grep -q "^queue.type:" "$LOGSTASH_YML"; then
    sed -i "s/^queue.type:.*/queue.type: persisted/" "$LOGSTASH_YML"
  else
    echo "queue.type: persisted" >> "$LOGSTASH_YML"
  fi

  # Update or append queue.max_bytes
  if grep -q "^queue.max_bytes:" "$LOGSTASH_YML"; then
    sed -i "s/^queue.max_bytes:.*/queue.max_bytes: ${QUEUE_SIZE}/" "$LOGSTASH_YML"
  else
    echo "queue.max_bytes: ${QUEUE_SIZE}" >> "$LOGSTASH_YML"
  fi
else
  cat >> "$LOGSTASH_YML" <<EOF
queue.type: persisted
queue.max_bytes: ${QUEUE_SIZE}
EOF
fi

success "Persistent queue configured (type: persisted, max: ${QUEUE_SIZE})."

# ── 9. Validate Logstash config ───────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Validating Logstash pipeline configuration..."
if /usr/share/logstash/bin/logstash --config.test_and_exit \
     -f "$LOGSTASH_CONF" 2>&1 | tail -5; then
  success "Logstash config validation passed."
else
  warn "Config validation returned warnings — check output above."
fi

# ── 10. Enable and start Logstash service ────────────────────────────────────
info "Enabling and starting Logstash service..."
systemctl enable logstash
systemctl restart logstash
success "Logstash service is running."

# ── 11. Verify ────────────────────────────────────────────────────────────────
echo -e "\n${BOLD}────────────────────────────────────────────────────${NC}"
info "Verifying Logstash service status..."
systemctl is-active --quiet logstash \
  && echo -e "  ${GREEN}▸${NC} logstash is active (running)" \
  || echo -e "  ${RED}▸${NC} logstash is NOT running — check: journalctl -u logstash -n 50"

echo -e "\n${GREEN}${BOLD}✔  Logstash installation and configuration complete!${NC}"
echo -e "${BOLD}════════════════════════════════════════════════════${NC}\n"

info "Configuration summary:"
echo -e "  ${GREEN}▸${NC} Pipeline  : ${LOGSTASH_CONF}"
echo -e "  ${GREEN}▸${NC} JVM opts  : ${JVM_OPTIONS}  (-Xms${JVM_MEM} -Xmx${JVM_MEM})"
echo -e "  ${GREEN}▸${NC} Queue     : persisted, max ${QUEUE_SIZE}  (${LOGSTASH_YML})"
echo -e "  ${GREEN}▸${NC} Input     : syslog port ${SYSLOG_PORT}"
echo -e "  ${GREEN}▸${NC} Output    : POST → ${OUTPUT_URL}"
echo ""
info "Useful commands:"
echo -e "  ${CYAN}▸${NC} journalctl -u logstash -f              # follow logs"
echo -e "  ${CYAN}▸${NC} systemctl status logstash              # service status"
echo -e "  ${CYAN}▸${NC} /usr/share/logstash/bin/logstash --config.test_and_exit -f ${LOGSTASH_CONF}"
echo ""
