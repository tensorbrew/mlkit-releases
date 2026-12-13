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

# 3. Install base + Deep Learning dependencies into Python 3.12 venv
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

# 4. Restart backend if already running on this port
pkill -f "run_server.py" >/dev/null 2>&1 || true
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

echo "========================================================"
echo "[+] MLKit backend is running on port $PORT."
echo "    Run Step 2 in Colab to open the private MLKit UI URL:"
echo "    from google.colab import output; print(output.eval_js('google.colab.kernel.proxyPort($PORT)'))"
echo "    Logs: $INSTALL_DIR/backend.log"
echo "========================================================"
