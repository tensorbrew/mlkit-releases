#!/usr/bin/env bash
set -euo pipefail

echo "========================================================"
echo " Starting MLKit Google Colab Bare-Metal Setup (Py 3.12)"
echo "========================================================"

INSTALL_DIR="${MLKIT_DIR:-/content/mlkit}"
VENV_DIR="${MLKIT_VENV:-/content/mlkit_venv}"
PORT="${PORT:-8000}"
BUNDLE_URL="${MLKIT_BUNDLE_URL:-https://github.com/tensorbrew/mlkit-releases/releases/latest/download/mlkit-colab-linux-x86_64.tar.gz}"

# 1. Install uv & provision isolated Python 3.12 venv (with pip for Deep Learning UI installs)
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
mkdir -p "$INSTALL_DIR"
echo "[+] Downloading MLKit release bundle..."
curl -fsSL "$BUNDLE_URL" -o /tmp/mlkit-colab.tar.gz
tar -xzf /tmp/mlkit-colab.tar.gz -C "$INSTALL_DIR"
rm -f /tmp/mlkit-colab.tar.gz

# 3. Install base dependencies into Python 3.12 venv
echo "[+] Installing Python dependencies..."
uv pip install --python "$VENV_DIR/bin/python" -r "$INSTALL_DIR/requirements_frozen.txt"
if [ -s "$INSTALL_DIR/requirements.txt" ]; then
    uv pip install --python "$VENV_DIR/bin/python" -r "$INSTALL_DIR/requirements.txt"
fi

# 4. Restart backend if already running on this port
pkill -f "run_server.py" >/dev/null 2>&1 || true
pkill -f "cloudflared tunnel --url http://localhost:$PORT" >/dev/null 2>&1 || true
sleep 1

# 5. Start FastAPI backend (serves both API and compiled frontend_dist)
echo "[+] Starting MLKit backend on port $PORT..."
cd "$INSTALL_DIR"
DATA_DIR="${MLKIT_DATA_DIR:-$INSTALL_DIR}"
mkdir -p "$DATA_DIR"
FRONTEND_DIST="$INSTALL_DIR/frontend_dist" \
MLKIT_DATA_DIR="$DATA_DIR" \
DATABASE_URL="${DATABASE_URL:-sqlite:///$DATA_DIR/mlkit.db}" \
PORT="$PORT" \
nohup "$VENV_DIR/bin/python" "$INSTALL_DIR/run_server.py" > "$INSTALL_DIR/backend.log" 2>&1 &

echo "[+] Waiting for backend to become ready..."
for i in $(seq 1 45); do
    if curl -fsS "http://127.0.0.1:$PORT/api/v1/system-specs" >/dev/null 2>&1; then
        echo "[+] Backend is ready!"
        break
    fi
    sleep 2
done

# 6. Expose UI via cloudflared tunnel
if ! command -v cloudflared >/dev/null 2>&1; then
    echo "[+] Downloading cloudflared..."
    curl -fsSL https://github.com/cloudflare/cloudflared/releases/latest/download/cloudflared-linux-amd64 -o /usr/local/bin/cloudflared
    chmod +x /usr/local/bin/cloudflared
fi

nohup cloudflared tunnel --url "http://localhost:$PORT" > "$INSTALL_DIR/tunnel.log" 2>&1 &
TUNNEL_URL=""
for i in $(seq 1 20); do
    TUNNEL_URL=$(grep -oE "https://[a-zA-Z0-9-]+\.trycloudflare\.com" "$INSTALL_DIR/tunnel.log" | head -n 1 || true)
    if [ -n "$TUNNEL_URL" ]; then
        break
    fi
    sleep 1
done

echo "========================================================"
if [ -n "$TUNNEL_URL" ]; then
    echo "[+] MLKit UI URL: $TUNNEL_URL"
else
    echo "[!] Tunnel URL not found yet; check $INSTALL_DIR/tunnel.log"
    echo "    Or in a Colab Python cell run:"
    echo "    from google.colab import output; output.serve_kernel_port_as_window($PORT)"
fi
echo "    Logs: $INSTALL_DIR/backend.log"
echo "========================================================"
