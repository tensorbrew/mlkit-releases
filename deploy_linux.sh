#!/usr/bin/env bash
set -euo pipefail

# Bare-metal Linux server installer/updater for MLKit (Python 3.12, x86_64)
# Usage:
#   curl -fsSL https://raw.githubusercontent.com/tensorbrew/mlkit-releases/main/deploy_linux.sh | bash
# Options (flags or env vars):
#   --data-dir <path>  Directory for database, uploads, models, and storage (default: ~/.mlkit_data)
#   --systemd          Install and start a user-level systemd service (mlkit.service)
#   --foreground       Run backend in the foreground instead of backgrounding
#   --tunnel           Expose the UI via a temporary cloudflared tunnel

USE_SYSTEMD="${MLKIT_SYSTEMD:-0}"
FOREGROUND="${MLKIT_FOREGROUND:-0}"
ENABLE_TUNNEL="${MLKIT_TUNNEL:-0}"
DATA_DIR="${MLKIT_DATA_DIR:-$HOME/.mlkit_data}"

while [ "$#" -gt 0 ]; do
    case "$1" in
        --data-dir)
            if [ "$#" -lt 2 ] || [ -z "${2:-}" ]; then
                echo "[!] --data-dir requires a directory path"
                exit 1
            fi
            DATA_DIR="$2"
            shift 2
            ;;
        --data-dir=*)
            DATA_DIR="${1#--data-dir=}"
            if [ -z "$DATA_DIR" ]; then
                echo "[!] --data-dir requires a directory path"
                exit 1
            fi
            shift
            ;;
        --systemd) USE_SYSTEMD=1; shift ;;
        --foreground) FOREGROUND=1; shift ;;
        --tunnel) ENABLE_TUNNEL=1; shift ;;
        *)
            echo "[!] Unknown option: $1"
            echo "    Supported options: --data-dir <path>, --systemd, --foreground, --tunnel"
            exit 1
            ;;
    esac
done

echo "========================================================"
echo " Starting MLKit Linux Server Setup (Py 3.12, x86_64)"
echo "========================================================"

INSTALL_DIR="${MLKIT_DIR:-$HOME/.local/share/mlkit}"
VENV_DIR="${MLKIT_VENV:-$HOME/.local/share/mlkit_venv}"
mkdir -p "$DATA_DIR"
DATA_DIR="$(cd "$DATA_DIR" && pwd)"
PORT="${PORT:-8000}"
BUNDLE_URL="${MLKIT_BUNDLE_URL:-https://github.com/tensorbrew/mlkit-releases/releases/latest/download/mlkit-colab-linux-x86_64.tar.gz}"

# 1. Install uv & provision isolated Python 3.12 venv
if ! command -v uv >/dev/null 2>&1; then
    echo "[+] Installing uv..."
    curl -LsSf https://astral.sh/uv/install.sh | sh
    export PATH="$HOME/.local/bin:$PATH"
fi

if [ ! -x "$VENV_DIR/bin/python" ]; then
    echo "[+] Creating Python 3.12 virtual environment at $VENV_DIR..."
    uv venv "$VENV_DIR" --python 3.12 --seed
else
    echo "[+] Reusing existing Python 3.12 environment at $VENV_DIR."
fi

# 2. Download & extract compiled MLKit bundle
mkdir -p "$INSTALL_DIR" "$DATA_DIR"
echo "[+] Downloading MLKit release bundle..."
curl -fsSL "$BUNDLE_URL" -o /tmp/mlkit-linux.tar.gz
tar -xzf /tmp/mlkit-linux.tar.gz -C "$INSTALL_DIR"
rm -f /tmp/mlkit-linux.tar.gz

# 3. Install Python + Deep Learning dependencies into isolated venv
echo "[+] Installing Python dependencies..."
uv pip install --python "$VENV_DIR/bin/python" -r "$INSTALL_DIR/requirements_frozen.txt"
if [ -s "$INSTALL_DIR/requirements.txt" ]; then
    uv pip install --python "$VENV_DIR/bin/python" -r "$INSTALL_DIR/requirements.txt"
fi

echo "[+] Installing Deep Learning dependencies..."
if command -v nvidia-smi >/dev/null 2>&1 && nvidia-smi >/dev/null 2>&1; then
    echo "[+] NVIDIA GPU detected — installing CUDA-enabled PyTorch (cu126)..."
    uv pip install --python "$VENV_DIR/bin/python" --index-url https://download.pytorch.org/whl/cu126 torch torchvision torchaudio
else
    echo "[+] No GPU detected — installing CPU-only PyTorch..."
    uv pip install --python "$VENV_DIR/bin/python" --extra-index-url https://download.pytorch.org/whl/cpu torch torchvision torchaudio
fi
if [ -s "$INSTALL_DIR/requirements_dl.txt" ]; then
    uv pip install --python "$VENV_DIR/bin/python" -r "$INSTALL_DIR/requirements_dl.txt"
fi
uv pip install --python "$VENV_DIR/bin/python" --no-deps timm==1.0.31

# 4. Stop any previous instance running from this install
pkill -f "$INSTALL_DIR/run_server.py" >/dev/null 2>&1 || true
if [ "$ENABLE_TUNNEL" = "1" ]; then
    pkill -f "cloudflared tunnel --url http://localhost:$PORT" >/dev/null 2>&1 || true
fi
sleep 1

DB_URL="${DATABASE_URL:-sqlite:///$DATA_DIR/mlkit.db}"

# 5. Start FastAPI backend
if [ "$USE_SYSTEMD" = "1" ]; then
    if ! command -v systemctl >/dev/null 2>&1; then
        echo "[!] systemctl not found; cannot configure systemd service."
        exit 1
    fi
    SERVICE_DIR="$HOME/.config/systemd/user"
    SERVICE_FILE="$SERVICE_DIR/mlkit.service"
    mkdir -p "$SERVICE_DIR"
    cat > "$SERVICE_FILE" <<EOF
[Unit]
Description=MLKit No-Code Platform Backend
After=network.target

[Service]
Type=simple
WorkingDirectory=$INSTALL_DIR
Environment="FRONTEND_DIST=$INSTALL_DIR/frontend_dist"
Environment="MLKIT_DATA_DIR=$DATA_DIR"
Environment="DATABASE_URL=$DB_URL"
Environment="PORT=$PORT"
ExecStart=$VENV_DIR/bin/python $INSTALL_DIR/run_server.py
Restart=on-failure
RestartSec=5

[Install]
WantedBy=default.target
EOF
    systemctl --user daemon-reload
    systemctl --user enable --now mlkit.service
    systemctl --user restart mlkit.service
    echo "[+] Installed and started systemd user service: mlkit.service"
elif [ "$FOREGROUND" = "1" ]; then
    echo "[+] Starting MLKit backend in foreground on port $PORT..."
    cd "$INSTALL_DIR"
    FRONTEND_DIST="$INSTALL_DIR/frontend_dist" \
    MLKIT_DATA_DIR="$DATA_DIR" \
    DATABASE_URL="$DB_URL" \
    PORT="$PORT" \
    exec "$VENV_DIR/bin/python" "$INSTALL_DIR/run_server.py"
else
    echo "[+] Starting MLKit backend on port $PORT..."
    cd "$INSTALL_DIR"
    FRONTEND_DIST="$INSTALL_DIR/frontend_dist" \
    MLKIT_DATA_DIR="$DATA_DIR" \
    DATABASE_URL="$DB_URL" \
    PORT="$PORT" \
    nohup "$VENV_DIR/bin/python" "$INSTALL_DIR/run_server.py" > "$INSTALL_DIR/backend.log" 2>&1 &
fi

# 6. Wait for backend health check
echo "[+] Waiting for backend to become ready..."
READY=0
for i in $(seq 1 45); do
    if curl -fsS "http://127.0.0.1:$PORT/api/v1/system-specs" >/dev/null 2>&1; then
        echo "[+] Backend is ready!"
        READY=1
        break
    fi
    sleep 2
done

if [ "$READY" != "1" ]; then
    echo "[!] Backend did not respond in time. Check logs: $INSTALL_DIR/backend.log"
fi

# 7. Optional cloudflared tunnel
TUNNEL_URL=""
if [ "$ENABLE_TUNNEL" = "1" ]; then
    if ! command -v cloudflared >/dev/null 2>&1; then
        echo "[+] Downloading cloudflared..."
        curl -fsSL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o /tmp/cloudflared
        chmod +x /tmp/cloudflared
        if [ -w /usr/local/bin ]; then
            mv /tmp/cloudflared /usr/local/bin/cloudflared
            CLOUDFLARED_BIN="/usr/local/bin/cloudflared"
        else
            mkdir -p "$HOME/.local/bin"
            mv /tmp/cloudflared "$HOME/.local/bin/cloudflared"
            CLOUDFLARED_BIN="$HOME/.local/bin/cloudflared"
        fi
    else
        CLOUDFLARED_BIN="$(command -v cloudflared)"
    fi

    nohup "$CLOUDFLARED_BIN" tunnel --url "http://localhost:$PORT" > "$INSTALL_DIR/tunnel.log" 2>&1 &
    for i in $(seq 1 20); do
        TUNNEL_URL=$(grep -oE "https://[a-zA-Z0-9-]+\.trycloudflare\.com" "$INSTALL_DIR/tunnel.log" | head -n 1 || true)
        if [ -n "$TUNNEL_URL" ]; then
            break
        fi
        sleep 1
    done
fi

echo "========================================================"
echo "[+] MLKit Local URL:  http://localhost:$PORT"
if [ -n "$TUNNEL_URL" ]; then
    echo "[+] MLKit Tunnel URL: $TUNNEL_URL"
fi
echo "    Install Dir:      $INSTALL_DIR"
echo "    Data Dir:         $DATA_DIR"
echo "    Database:         $DB_URL"
if [ "$USE_SYSTEMD" = "1" ]; then
    echo "    Logs:             journalctl --user -u mlkit.service -f"
else
    echo "    Logs:             $INSTALL_DIR/backend.log"
fi
echo "========================================================"
