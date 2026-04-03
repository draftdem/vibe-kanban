# Self-Hosting Vibe Kanban on Windows + WSL2 with Remote Access

This guide documents a working setup for self-hosting Vibe Kanban on a Windows PC with WSL2 and accessing it from phones, laptops, or other devices on your LAN or VPN. It was built through hands-on experimentation, including all the dead ends, so you don't have to repeat them.

---

## Architecture Overview

```
Browser (phone/laptop/PC)
    ↓ HTTPS
Caddy (Windows native, ports 4433/4434)
    ├── :4433 → :3333  (Remote/Cloud in Docker on WSL)
    └── :4434 → :3002  (Desktop backend in WSL, prod binary with embedded frontend)

WSL2 (Ubuntu):
    ├── Docker Compose:
    │   ├── PostgreSQL (:5433)
    │   ├── ElectricSQL (internal)
    │   └── Remote Server (:3333) — Cloud kanban + API
    └── Desktop Server (:3002) — release binary with embedded prod frontend
        └── Connects to Remote via https://<LAN_IP>:4433 (through Caddy)

MCP (opencode):
    └── Connects to Desktop backend :3002 via VIBE_BACKEND_URL
```

**Why two ports?** Port `4433` fronts the Remote/Cloud server (team sync, ElectricSQL). Port `4434` fronts the Desktop backend which serves the main UI and MCP API.

**Why Caddy on Windows (not WSL)?** WSL2 networking is tricky. Caddy running natively on Windows sidesteps the WSL port-forwarding headaches and connects cleanly to `127.0.0.1:<port>` (WSL auto-forwards its ports to Windows localhost).

---

## Prerequisites

- Windows 10 or 11 with WSL2 (Ubuntu recommended)
- Docker Desktop, or Docker installed inside WSL
- Node.js 20+ and pnpm installed in WSL
- Rust toolchain installed in WSL (`rustup`)
- Git

---

## Step 1: Clone and Install

```bash
git clone https://github.com/BloopAI/vibe-kanban.git
cd vibe-kanban
pnpm i
```

---

## Step 2: OAuth App (Optional)

You can skip OAuth entirely and use local email/password auth instead (see Step 3). Local auth is much simpler for self-hosting because OAuth PKCE requires a Secure Context (HTTPS), which adds complexity.

If you do want GitHub OAuth:

1. Go to GitHub Settings → Developer settings → OAuth Apps → New OAuth App
2. Set the callback URL to `https://<YOUR_LAN_IP>:4433/auth/github/callback`
3. Note the Client ID and Secret

---

## Step 3: Configure `.env.remote`

Create `crates/remote/.env.remote`:

```env
VIBEKANBAN_REMOTE_JWT_SECRET=<generate with: openssl rand -base64 48>
ELECTRIC_ROLE_PASSWORD=remote
GITHUB_OAUTH_CLIENT_ID=<your_id_or_leave_empty>
GITHUB_OAUTH_CLIENT_SECRET=<your_secret_or_leave_empty>
GOOGLE_OAUTH_CLIENT_ID=
GOOGLE_OAUTH_CLIENT_SECRET=
VITE_RELAY_API_BASE_URL=http://localhost:8082
LOOPS_EMAIL_API_KEY=
REMOTE_SERVER_PORTS=0.0.0.0:3333:8081
SELF_HOST_LOCAL_AUTH_EMAIL=admin@example.com
SELF_HOST_LOCAL_AUTH_PASSWORD=YourStrongPassword
LOOPS_INVITE_TEMPLATE_ID=cmhvy2wgs3s13z70i1pxakij9
LOOPS_REVIEW_READY_TEMPLATE_ID=cmj47k5ge16990iylued9by17
LOOPS_REVIEW_FAILED_TEMPLATE_ID=cmj49ougk1c8s0iznavijdqpo
```

Key decisions:

- `REMOTE_SERVER_PORTS=0.0.0.0:3333:8081` binds to all interfaces so Caddy (on Windows) can reach it. If you use `127.0.0.1:3333:8081`, Caddy can't connect.
- `SELF_HOST_LOCAL_AUTH_*` enables email/password login without OAuth. No HTTPS requirement, no PKCE. Simpler.
- Do **not** set `PUBLIC_BASE_URL`. Setting it to an HTTPS URL caused backend-to-backend communication failures in testing.
- Port `3000` is often taken on Windows/WSL. `3333` works fine.

---

## Step 4: Start the Remote/Cloud Stack (Docker)

```bash
cd ~/path/to/vibe-kanban
eval $(ssh-agent -s)
docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote up --build -d
```

Wait for the health check to pass:

```bash
curl http://localhost:3333/v1/health
```

You should see a JSON response. The `eval $(ssh-agent -s)` is needed because `docker-compose.yml` references SSH for its build context.

---

## Step 5: Build the Desktop Client

This is a one-time build (unless you change the LAN IP or ports, in which case you rebuild the frontend).

### 5a. Install Build Dependencies

If you don't have a system `gcc` available in WSL, conda is a reliable option:

```bash
conda install -y gcc_linux-64 gxx_linux-gnu-gnu sysroot_linux-64 pkg-config openssl libclang

# Create compiler symlinks in conda bin:
ln -sf /path/to/conda/bin/x86_64-conda-linux-gnu-cc /path/to/conda/bin/cc
ln -sf /path/to/conda/bin/x86_64-conda-linux-gnu-gcc /path/to/conda/bin/gcc
```

Set these environment variables before building (adjust paths for your conda install):

```bash
export PATH="/path/to/conda/bin:$HOME/.cargo/bin:$PATH"
export CC=x86_64-conda-linux-gnu-cc
export CXX=x86_64-conda-linux-gnu-g++
export PKG_CONFIG_PATH=/path/to/conda/lib/pkgconfig
export LIBCLANG_PATH=/path/to/conda/lib
export BINDGEN_EXTRA_CLANG_ARGS='-isystem /path/to/conda/lib/gcc/x86_64-conda-linux-gnu/<version>/include -isystem /path/to/conda/x86_64-conda-linux-gnu/sysroot/usr/include'
export C_INCLUDE_PATH=<same paths, colon-separated>

# CRITICAL: unset these before cargo build
unset CFLAGS CXXFLAGS
```

The `unset CFLAGS CXXFLAGS` step matters. Conda injects `-O2` into `CFLAGS`, which breaks `aws-lc-sys`'s `jitterentropy` component that must compile without optimizations.

### 5b. Build the Frontend (Production)

```bash
VITE_VK_SHARED_API_BASE=https://<YOUR_LAN_IP>:4433 pnpm -C packages/local-web build
```

`VITE_VK_SHARED_API_BASE` is baked into the compiled JavaScript at build time. It must be the HTTPS Caddy URL that browsers will use to reach the Remote/Cloud API. If your IP address changes or you use a different port, you need to rebuild.

### 5c. Build the Backend (Release)

```bash
unset CFLAGS CXXFLAGS
cargo build --release --bin server
```

The output is `target/release/server`, a single ~134MB binary that serves both the API and the embedded frontend. One process, one port.

### Build Troubleshooting

| Error | Fix |
|-------|-----|
| `jitterentropy-base.c: error: must not be compiled with optimizations` | `unset CFLAGS CXXFLAGS` before `cargo build` |
| `stdarg.h: No such file or directory` | Set `BINDGEN_EXTRA_CLANG_ARGS` with correct sysroot include paths |
| `libclang.so not found` | Set `LIBCLANG_PATH` to your conda lib directory |

---

## Step 6: Caddy on Windows (HTTPS Reverse Proxy)

### Why Caddy Is Needed

The browser's Web Crypto API (`crypto.randomUUID`, `crypto.subtle`) only works in a Secure Context, meaning HTTPS or localhost. Accessing Vibe Kanban by LAN IP over plain HTTP breaks ElectricSQL sync, OAuth PKCE, and other frontend features that rely on these APIs.

Caddy generates self-signed certificates automatically and handles HTTPS termination.

### Install Caddy

Download the Windows binary from https://github.com/caddyserver/caddy/releases (pick `windows_amd64.zip`). Extract `caddy.exe` to `C:\caddy\`.

### Create `C:\caddy\Caddyfile`

```
{
    auto_https disable_redirects
}

https://<YOUR_LAN_IP>:4433 {
    tls internal
    reverse_proxy 127.0.0.1:3333
}

https://<YOUR_LAN_IP>:4434 {
    tls internal
    reverse_proxy 127.0.0.1:3002
}
```

Two notes:

- `auto_https disable_redirects` stops Caddy from trying to bind port 80. Binding 80 requires admin rights; this avoids the issue.
- `tls internal` tells Caddy to generate and manage its own self-signed CA. No external certificate needed.

### Run Caddy

Open a terminal in `C:\caddy\` and run:

```cmd
caddy.exe run
```

On first run, Caddy will generate its root CA and install it in the Windows certificate store automatically.

---

## Step 7: Windows Firewall

Open PowerShell as Administrator:

```powershell
New-NetFirewallRule -DisplayName "Vibe Kanban Caddy" -Direction Inbound -Action Allow -Protocol TCP -LocalPort 4433,4434 -Profile Any
```

Check your WiFi network profile:

```powershell
Get-NetConnectionProfile
```

If `NetworkCategory` is `Public`, the firewall blocks all incoming connections by default even with explicit rules. Either change it:

```powershell
Set-NetConnectionProfile -InterfaceIndex <N> -NetworkCategory Private
```

Or the `-Profile Any` in the rule above covers Public as well, so you should be fine either way.

---

## Step 8: WSL Port Forwarding

You do **not** need `netsh interface portproxy` when Caddy runs on Windows. WSL2 automatically forwards its ports to Windows localhost, and Caddy reaches them at `127.0.0.1:<port>`.

If you added a portproxy rule for port 3002 at some point, remove it:

```cmd
netsh interface portproxy delete v4tov4 listenport=3002 listenaddress=0.0.0.0
```

Portproxy breaks WebSocket connections on port 3002. WSL's built-in auto-forwarding handles WebSocket correctly.

---

## Step 9: Trust Caddy's CA on Remote Devices

Caddy installs its root CA automatically on the Windows PC. For other devices, you need to install it manually.

**Certificate location:** `C:\Users\<username>\AppData\Roaming\Caddy\pki\authorities\local\root.crt`

Transfer this file to each device, then:

- **Windows laptop:** Double-click the file → Install Certificate → Local Machine → Trusted Root Certification Authorities
- **Android:** Settings → Security → Install CA certificate → select the file
- **iPhone:** Open the file on the device → Install Profile → then go to Settings → General → About → Certificate Trust Settings → toggle the Caddy certificate on

---

## Step 10: The `start.sh` Script (WSL)

This script starts both the Docker stack and the Desktop backend. Place it in the repo root:

```bash
#!/bin/bash
set -e

cd "$(dirname "$0")"

LAN_IP="192.168.50.170"  # Change to your LAN IP
CADDY_CA="/mnt/c/Users/<username>/AppData/Roaming/Caddy/pki/authorities/local/root.crt"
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

echo -e "\n${YELLOW}[1/2] Remote/Cloud (Docker)...${NC}"
if docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote ps --status running 2>/dev/null | grep -q remote-server; then
    echo -e "  ${GREEN}✓ Already running${NC}"
else
    eval $(ssh-agent -s) > /dev/null 2>&1
    docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote up --build -d
    echo -n "  Waiting"
    for i in $(seq 1 60); do
        if curl -sf http://localhost:3333/v1/health > /dev/null 2>&1; then
            echo -e "\n  ${GREEN}✓ Remote on :3333${NC}"
            break
        fi
        echo -n "."
        sleep 2
    done
fi

echo -e "\n${YELLOW}[2/2] Desktop (production)...${NC}"
if curl -sf http://127.0.0.1:3002/health > /dev/null 2>&1; then
    echo -e "  ${GREEN}✓ Already running${NC}"
else
    export HOST=0.0.0.0
    export PORT=3002
    export VK_SHARED_API_BASE="https://${LAN_IP}:4433"
    export VK_ALLOWED_ORIGINS="http://localhost:3002,https://${LAN_IP}:4434"
    export DISABLE_WORKTREE_CLEANUP=1
    export RUST_LOG=info
    [ -n "$CA_BUNDLE" ] && export SSL_CERT_FILE="$CA_BUNDLE"
    ./target/release/server &
    BACKEND_PID=$!
    echo -n "  Waiting"
    for i in $(seq 1 30); do
        if curl -sf http://127.0.0.1:3002/health > /dev/null 2>&1; then
            echo -e "\n  ${GREEN}✓ Desktop on :3002 (PID: $BACKEND_PID)${NC}"
            break
        fi
        echo -n "."
        sleep 1
    done
fi

echo -e "\n${GREEN}=== Ready ===${NC}"
echo -e "  Cloud:    https://${LAN_IP}:4433"
echo -e "  Desktop:  https://${LAN_IP}:4434"
echo -e "  ${YELLOW}Ctrl+C to stop${NC}"
wait
```

### Environment Variable Reference

| Variable | Purpose |
|----------|---------|
| `VK_SHARED_API_BASE` | Tells the backend what URL to return for ElectricSQL shape requests. Must be the HTTPS Caddy URL. The frontend reads this from `/api/info` at runtime. |
| `VK_ALLOWED_ORIGINS` | CORS whitelist. Include every origin browsers use to reach the backend. |
| `SSL_CERT_FILE` | CA bundle path for the Rust backend's TLS verification. Without this, the backend rejects Caddy's self-signed cert with `UnknownIssuer`. |
| `DISABLE_WORKTREE_CLEANUP` | Prevents cleanup of git worktrees on startup. Useful for persistent dev environments. |
| `HOST=0.0.0.0` | Binds the Desktop backend to all interfaces so Caddy can reach it. |

---

## Step 11: Windows Auto-Start

Create `C:\caddy\start-all.vbs`:

```vbs
Set WshShell = CreateObject("WScript.Shell")
WshShell.Run "cmd /c ""cd /d C:\caddy && caddy.exe run > C:\caddy\caddy.log 2>&1""", 0, False
WshShell.Run "wsl bash -c ""cd ~/WORK/vibe-kanban && bash start.sh > /tmp/vk-start.log 2>&1""", 0, False
```

To run this on login, press `Win+R`, type `shell:startup`, and place a shortcut to `start-all.vbs` there.

**Logs:**
- Caddy: `C:\caddy\caddy.log`
- WSL backend: `/tmp/vk-start.log` (inside WSL)

---

## Step 12: MCP Integration with opencode

Add this to `~/.config/opencode/opencode.json`:

```json
{
  "mcp": {
    "vibe_kanban": {
      "type": "local",
      "command": ["npx", "-y", "vibe-kanban@latest", "--mcp"],
      "enabled": true,
      "environment": {
        "VIBE_BACKEND_URL": "http://127.0.0.1:3002"
      }
    }
  }
}
```

The MCP reads `VIBE_BACKEND_URL` to know where the Desktop backend is. Point it at the local port (not the Caddy HTTPS URL) since MCP runs in WSL where the backend is directly reachable.

---

## Step 13: Database Reset (Fresh Start)

If you want to wipe everything and start over:

```bash
# Stop the backend process first (Ctrl+C in start.sh, or kill the PID)

# Tear down Docker containers and volumes
docker compose -f crates/remote/docker-compose.yml --env-file crates/remote/.env.remote down -v

# Remove local SQLite databases
rm -f dev_assets/db.sqlite dev_assets/db.v2.sqlite

# Start fresh
bash start.sh
```

---

## Common Issues and Solutions

### 1. `crypto.randomUUID is not a function`

Browser Secure Context issue. You're accessing the app over HTTP by LAN IP. Plain HTTP doesn't qualify as a Secure Context. Set up Caddy with HTTPS (Steps 6-9).

### 2. Electric sync times out, falls back to HTTP polling

The frontend is sending ElectricSQL shape requests to the wrong URL. Check what `/api/info` returns for `shared_api_base`. It must be the HTTPS Caddy URL, not `http://localhost`. Controlled by `VK_SHARED_API_BASE` in `start.sh`.

### 3. `UnknownIssuer` TLS errors in the backend log

The Rust backend doesn't trust Caddy's self-signed certificate. Fix: set `SSL_CERT_FILE` to a CA bundle that includes the Caddy root cert appended to the system CA bundle. The `start.sh` script handles this automatically if the Caddy CA file exists at the expected path.

### 4. `connection refused` on port 3002 in Caddy logs

Either the Desktop backend isn't running, or a `netsh portproxy` rule is interfering. Remove any portproxy for port 3002 (Step 8) and rely on WSL's built-in auto-forwarding.

### 5. `ERR_TIMED_OUT` from remote devices

Windows Firewall is blocking the connection. Check your network profile (Public vs Private) and verify the firewall rule exists (Step 7).

### 6. OAuth error: `Cannot read properties of undefined (reading 'digest')`

PKCE uses `crypto.subtle`, which requires HTTPS. Either set up Caddy, or switch to local auth (`SELF_HOST_LOCAL_AUTH_*` in `.env.remote`) and skip OAuth entirely.

### 7. `jitterentropy must not be compiled with optimizations`

Conda injects `-O2` via `CFLAGS`. Run `unset CFLAGS CXXFLAGS` before `cargo build --release`.

### 8. SSH agent error during docker compose

Run `eval $(ssh-agent -s)` before the `docker compose` command. The `start.sh` script does this automatically.

### 9. Port 3333 already in use

Change `REMOTE_SERVER_PORTS` in `.env.remote` to a free port. Update the Caddyfile to match. Rebuild the frontend if you also change the Caddy port.

### 10. WSL can't resolve custom hostnames

WSL2 doesn't use the router's DNS by default. Either add entries to `/etc/hosts` inside WSL, or use IP addresses directly everywhere in the config.

---

## Known Limitations

- **WebSocket for draft auto-save** (`/api/scratch/*/stream/ws`) sometimes fails through Caddy. HTTP fallback kicks in and data is still saved.
- **Workspace chat** may need a page refresh on first load due to a WebSocket connection race condition.
- **ElectricSQL shape sync** has a 3-second timeout before switching to HTTP polling. Expect a brief delay on initial page load.
- **Discord online count** always fails in this setup. The self-hosted instance has no direct internet access to Discord's API. This is cosmetic and doesn't affect functionality.
