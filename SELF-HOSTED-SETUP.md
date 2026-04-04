# Vibe Kanban — Self-Hosted Setup (Windows + WSL2 + LAN Access)

## Итоговая архитектура

```
WSL2 (Ubuntu-24.04):
├── Docker Compose (--profile relay):
│   ├── PostgreSQL         :8801  (внешний, для прямого доступа к БД)
│   ├── ElectricSQL         internal (real-time sync, только внутри Docker)
│   ├── Remote Server      :8803  (Cloud kanban + API)
│   └── Relay Server       :8804  (tunnel для Remote Access)
└── Desktop Server         :8805  (release binary + встроенный frontend)
    └── Запускается из start.sh

Windows:
├── Caddy                  :8843 → :8803  (HTTPS для Cloud)
│                          :8844 → :8804  (HTTPS для Relay)
└── start-all.vbs          (запускает Caddy + WSL start.sh)
```

## Порты

| Сервис | WSL порт | Caddy HTTPS |
|--------|----------|-------------|
| PostgreSQL | :8801 | — |
| ElectricSQL | internal | — |
| Cloud/Remote Server | :8803 | :8843 |
| Relay Server | :8804 | :8844 |
| Desktop Server | :8805 | — (local only) |

## Как подключаемся

| Откуда | Куда | URL |
|--------|------|-----|
| ПК (локально) | Desktop | `http://localhost:8805` |
| ПК (локально) | Cloud | `http://localhost:8803` |
| ПК/ноутбук/телефон | Cloud HTTPS | `https://192.168.50.170:8843` |
| Телефон → паиринг | Desktop через relay | Cloud → Relay (:8844) → Desktop (:8805) |
| MCP (opencode) | Desktop API | `http://127.0.0.1:8805` |

## Авторизация

- **Email:** `admin`
- **Пароль:** `admin123`

## Файлы созданные/изменённые

| Файл | Что | Зачем |
|------|-----|-------|
| `crates/remote/.env.remote` | Создан | Конфигурация Docker: JWT, auth, relay URL, порты |
| `crates/remote/docker-compose.yml` | Изменён | Внешние порты PostgreSQL (:8801) и Relay (:8804) |
| `start.sh` | Создан | Запуск всего стека одной командой в WSL |
| `packages/local-web/dist/` | Пересобран | Prod-билд frontend с `VITE_VK_SHARED_API_BASE=https://192.168.50.170:8843` |
| `target/release/server` | Пересобран | Release бинарник Desktop со встроенным frontend |
| `C:\caddy\Caddyfile` | Создан | HTTPS reverse proxy на Windows |
| `C:\caddy\start-all.vbs` | Создан | Автозапуск без окон |
| `C:\caddy\stop-all.bat` | Создан | Остановка всего |
| `~/.config/opencode/opencode.json` | Изменён | `VIBE_BACKEND_URL=http://127.0.0.1:8805` для MCP |

> В git-репозитории изменений нет — все файлы либо в `.gitignore`, либо untracked.

## Содержимое ключевых файлов

### `crates/remote/.env.remote`

```env
VIBEKANBAN_REMOTE_JWT_SECRET=<generated>
ELECTRIC_ROLE_PASSWORD=remote
GITHUB_OAUTH_CLIENT_ID=<your_id>
GITHUB_OAUTH_CLIENT_SECRET=<your_secret>
VITE_RELAY_API_BASE_URL=https://192.168.50.170:8844
REMOTE_SERVER_PORTS=0.0.0.0:8803:8081
POSTGRES_EXTERNAL_PORT=8801
SELF_HOST_LOCAL_AUTH_EMAIL=admin
SELF_HOST_LOCAL_AUTH_PASSWORD=admin123
```

### `C:\caddy\Caddyfile`

```
{
    auto_https disable_redirects
}

https://192.168.50.170:8843 {
    tls internal
    reverse_proxy 127.0.0.1:8803
}

https://192.168.50.170:8844 {
    tls internal
    reverse_proxy 127.0.0.1:8804
}
```

### `C:\caddy\start-all.vbs`

```vbs
Set WshShell = CreateObject("WScript.Shell")
WshShell.Run "cmd /c ""cd /d C:\caddy && caddy.exe run > C:\caddy\caddy.log 2>&1""", 0, False
WshShell.Run "wsl bash -lc ""cd ~/WORK/vibe-kanban && bash start.sh > /tmp/vk-start.log 2>&1""", 0, False
```

### `C:\caddy\stop-all.bat`

```bat
@echo off
echo === Stopping Vibe Kanban ===
echo [1/3] Stopping Caddy...
taskkill /IM caddy.exe /F 2>nul && echo   OK || echo   Not running
echo [2/3] Stopping Desktop backend...
wsl bash -c "pkill -f 'target/release/server' 2>/dev/null && echo '  OK' || echo '  Not running'"
echo [3/3] Stopping Docker...
wsl bash -c "docker compose -f ~/WORK/vibe-kanban/crates/remote/docker-compose.yml --env-file ~/WORK/vibe-kanban/crates/remote/.env.remote --profile relay down 2>&1"
echo.
echo === All stopped ===
pause
```

## Ключевые конфигурационные решения

| Решение | Почему |
|---------|--------|
| `REMOTE_SERVER_PORTS=0.0.0.0:8803:8081` | Docker слушает на всех интерфейсах (LAN доступ) |
| `SELF_HOST_LOCAL_AUTH_*` | Локальный логин без OAuth (OAuth требует HTTPS для PKCE) |
| `VITE_RELAY_API_BASE_URL=https://192.168.50.170:8844` | Relay через Caddy HTTPS (build-time, зашит в Docker образ) |
| `VK_SHARED_API_BASE=https://192.168.50.170:8843` | Desktop бекенд сообщает фронтенду HTTPS URL через `/api/info` |
| `SSL_CERT_FILE=/tmp/ca-bundle-with-caddy.crt` | Desktop бекенд доверяет self-signed Caddy CA |
| `VK_TUNNEL=1` | Включает relay/tunnel режим на Desktop |
| `PUBLIC_BASE_URL` — не задан | Задавать HTTPS URL ломало бекенд-to-бекенд связь |
| Caddy на Windows, не в WSL | WSL2 networking ненадёжен для reverse proxy |
| Нет `netsh portproxy` для :8805 | Portproxy ломал WebSocket; WSL auto-forwarding работает |
| Порты 88xx | Редкий диапазон, не конфликтует со стандартными приложениями |

## Сравнение с документацией

| Документация | Мы | Разница |
|-------------|-----|---------|
| `docker compose up` на `:3000` | Docker на `:8803` | Порт 3000 был занят; выбрали 88xx диапазон |
| `pnpm run dev` (Vite + cargo watch) | Release binary + prod frontend | Prod для производительности |
| Caddy в WSL для `localhost:3001` | Caddy на Windows для LAN IP | WSL Caddy не работал для внешнего доступа |
| Caddy в Docker, Let's Encrypt, домен | Caddy на Windows, self-signed, IP | Нет домена, Caddy в Docker не видит WSL порты |
| `cloud.vibekanban.com` для паиринга | `https://192.168.50.170:8843` | Self-hosted Cloud вместо hosted |
| Relay — опционально | Relay включён (`--profile relay`) | Нужен для Remote Access с телефона |

## Проблемы и решения

| Проблема | Причина | Решение |
|----------|---------|---------|
| `crypto.randomUUID is not a function` | HTTP по IP = insecure context | Caddy HTTPS |
| `Electric sync timed out 3000ms` | Фронтенд ходил на `http://localhost` | `VK_SHARED_API_BASE` через HTTPS Caddy |
| `UnknownIssuer` TLS в бекенде | Rust не доверяет Caddy self-signed cert | `SSL_CERT_FILE` с Caddy CA |
| `connection refused` в Caddy для :8805 | portproxy ломал WebSocket | Убрали portproxy, WSL auto-forward |
| `ERR_TIMED_OUT` с ноутбука | WiFi сеть = Public profile | `Set-NetConnectionProfile -NetworkCategory Private` |
| `npx not found` при запуске из VBS | Non-interactive shell, нет `.bashrc` | Загрузка nvm/conda/cargo в `start.sh` |
| `jitterentropy must not compile with -O2` | Conda CFLAGS конфликт | `unset CFLAGS CXXFLAGS` при `cargo build --release` |
| Relay шёл на `ws://localhost:8082` | `VITE_RELAY_API_BASE_URL` build-time | Пересобрали Docker с HTTPS relay URL |

## Запуск и остановка

```
C:\caddy\start-all.vbs   — запустить всё (без окон)
C:\caddy\stop-all.bat    — остановить всё (с выводом в консоль)
```

## Логи

```
C:\caddy\caddy.log       — Caddy (Windows)
/tmp/vk-start.log        — WSL: Docker + Desktop
```

## Сброс БД (чистый старт)

```bash
# В WSL:
docker compose -f crates/remote/docker-compose.yml \
  --env-file crates/remote/.env.remote --profile relay down -v
rm -f dev_assets/db.sqlite dev_assets/db.v2.sqlite
# Затем запустить start.sh заново
```
