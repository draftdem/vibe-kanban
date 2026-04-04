#!/bin/bash
set -e

# Load personal overrides (not committed to git)
[ -f "$(dirname "$0")/start.env" ] && . "$(dirname "$0")/start.env"

# Load environment for non-interactive shells (launched from VBS/bat)
export NVM_DIR="$HOME/.nvm"
[ -s "$NVM_DIR/nvm.sh" ] && . "$NVM_DIR/nvm.sh"
[ -f "$HOME/.cargo/env" ] && . "$HOME/.cargo/env"
[ -f "${CONDA_SH:-}" ] && . "$CONDA_SH"
export PATH="$HOME/.local/bin:$PATH"

cd "$(dirname "$0")"

LAN_IP="${LAN_IP:?start.env: LAN_IP is required}"

# Ports (88xx range)
CLOUD_PORT=8803
RELAY_PORT=8804
DESKTOP_PORT=8805
CLOUD_HTTPS=8843
RELAY_HTTPS=8844

CADDY_CA="${CADDY_CA:-}"
CA_BUNDLE="/tmp/ca-bundle-with-caddy.crt"

GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

echo -e "${GREEN}=== Vibe Kanban Production Stack ===${NC}"

if [ -f "$CADDY_CA" ]; then
    cat /etc/ssl/certs/ca-certificates.crt "$CADDY_CA" > "$CA_BUNDLE" 2>/dev/null
    echo -e "  ${GREEN}✓ CA bundle ready${NC}"
else
    echo -e "  ${YELLOW}⚠ Caddy CA not found${NC}"
    CA_BUNDLE=""
fi

echo -e "\n${YELLOW}[1/2] Remote/Cloud + Relay (Docker)...${NC}"
if docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote --profile relay ps --status running 2>/dev/null | grep -q remote-server; then
    echo -e "  ${GREEN}✓ Already running${NC}"
else
    eval $(ssh-agent -s) > /dev/null 2>&1
    docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote --profile relay up --build -d
    echo -n "  Waiting"
    for i in $(seq 1 60); do
        if curl -sf http://localhost:${CLOUD_PORT}/v1/health > /dev/null 2>&1 && curl -sf http://localhost:${RELAY_PORT}/health > /dev/null 2>&1; then
            echo -e "\n  ${GREEN}✓ Cloud :${CLOUD_PORT}, Relay :${RELAY_PORT}${NC}"
            break
        fi
        echo -n "."
        sleep 2
    done
fi

echo -e "\n${YELLOW}[2/2] Desktop (production)...${NC}"
if curl -sf http://127.0.0.1:${DESKTOP_PORT}/health > /dev/null 2>&1; then
    echo -e "  ${GREEN}✓ Already running${NC}"
else
    export HOST=0.0.0.0
    export PORT=${DESKTOP_PORT}
    export VK_SHARED_API_BASE="https://${LAN_IP}:${CLOUD_HTTPS}"
    export VK_SHARED_RELAY_API_BASE="https://${LAN_IP}:${RELAY_HTTPS}"
    export VK_TUNNEL=1
    export VK_ALLOWED_ORIGINS="http://localhost:${DESKTOP_PORT},https://${LAN_IP}:${DESKTOP_PORT}"
    export DISABLE_WORKTREE_CLEANUP=1
    export RUST_LOG=info
    [ -n "$CA_BUNDLE" ] && export SSL_CERT_FILE="$CA_BUNDLE"
    ./target/release/server &
    BACKEND_PID=$!
    echo -n "  Waiting"
    for i in $(seq 1 30); do
        if curl -sf http://127.0.0.1:${DESKTOP_PORT}/health > /dev/null 2>&1; then
            echo -e "\n  ${GREEN}✓ Desktop :${DESKTOP_PORT} (PID: $BACKEND_PID)${NC}"
            break
        fi
        echo -n "."
        sleep 1
    done
fi

echo -e "\n${GREEN}=== Ready ===${NC}"
echo -e "  Cloud:    https://${LAN_IP}:${CLOUD_HTTPS}"
echo -e "  Relay:    https://${LAN_IP}:${RELAY_HTTPS}"
echo -e "  Desktop:  http://localhost:${DESKTOP_PORT} (local only)"
echo -e "  ${YELLOW}Ctrl+C to stop${NC}"
wait
