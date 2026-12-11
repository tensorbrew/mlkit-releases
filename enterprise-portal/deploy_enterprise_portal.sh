#!/usr/bin/env bash
set -e

echo "========================================================"
echo " Starting MLKit Enterprise Portal Deployment (Mode 2)"
echo "========================================================"

ORCHESTRATOR_MODE="docker"
PORTAL_DATABASE_URL="sqlite:////data/portal.db"
PORTAL_JWT_SECRET=""
MLKIT_LICENSE_VERIFY_URL="https://us-central1-nebr-info.cloudfunctions.net/verify_org_license"
PORTAL_BASE_DOMAIN=""
REAPER_INTERVAL_SECONDS="60"

while [[ "$#" -gt 0 ]]; do
    case $1 in
        --mode) ORCHESTRATOR_MODE="$2"; shift ;;
        --db-url) PORTAL_DATABASE_URL="$2"; shift ;;
        --jwt-secret) PORTAL_JWT_SECRET="$2"; shift ;;
        --license-url) MLKIT_LICENSE_VERIFY_URL="$2"; shift ;;
        --domain) PORTAL_BASE_DOMAIN="$2"; shift ;;
        --reaper-interval) REAPER_INTERVAL_SECONDS="$2"; shift ;;
        *) echo "Unknown parameter: $1"; exit 1 ;;
    esac
    shift
done

# 1. Check / Install Docker & Docker Compose
if ! [ -x "$(command -v docker)" ]; then
    echo "[-] Docker is not installed. Installing Docker..."
    curl -fsSL https://get.docker.com -o get-docker.sh
    sudo sh get-docker.sh
    sudo usermod -aG docker "$USER"
    rm -f get-docker.sh
    echo "[+] Docker installed successfully!"
else
    echo "[+] Docker is already installed."
fi

if ! [ -x "$(command -v docker-compose)" ] && ! docker compose version >/dev/null 2>&1; then
    echo "[-] Docker Compose not found. Installing..."
    sudo apt-get update
    sudo apt-get install -y docker-compose-plugin
    echo "[+] Docker Compose installed successfully!"
else
    echo "[+] Docker Compose is available."
fi

# 1b. Auto-install NVIDIA Container Toolkit if GPU is present (Docker mode)
DOCKER_CMD="docker"
if ! docker info >/dev/null 2>&1 && sudo docker info >/dev/null 2>&1; then
    DOCKER_CMD="sudo docker"
    echo "[*] Using 'sudo docker' for this session (re-login or run 'newgrp docker' later for passwordless docker)."
fi

if [ "$ORCHESTRATOR_MODE" != "kubernetes" ] && command -v nvidia-smi >/dev/null 2>&1; then
    if $DOCKER_CMD info 2>/dev/null | grep -qi "Runtimes:.*nvidia"; then
        echo "[+] NVIDIA Docker runtime is already configured."
    elif command -v apt-get >/dev/null 2>&1; then
        echo "[-] NVIDIA GPU detected, installing nvidia-container-toolkit..."
        curl -fsSL https://nvidia.github.io/libnvidia-container/gpgkey | sudo gpg --dearmor -o /usr/share/keyrings/nvidia-container-toolkit-keyring.gpg --yes
        curl -s -L https://nvidia.github.io/libnvidia-container/stable/deb/nvidia-container-toolkit.list | \
            sed 's#deb https://#deb [signed-by=/usr/share/keyrings/nvidia-container-toolkit-keyring.gpg] https://#g' | \
            sudo tee /etc/apt/sources.list.d/nvidia-container-toolkit.list >/dev/null
        sudo apt-get update
        sudo apt-get install -y nvidia-container-toolkit
        sudo nvidia-ctk runtime configure --runtime=docker
        sudo systemctl restart docker
        echo "[+] NVIDIA Container Toolkit installed and Docker restarted!"
    else
        echo "[!] NVIDIA GPU detected, but automatic nvidia-container-toolkit install only supports apt-get. Install nvidia-container-toolkit manually to enable GPU."
    fi
fi

# 1c. Pre-flight checks: ports 80/8010 & outbound HTTPS connectivity
if [ "$ORCHESTRATOR_MODE" != "kubernetes" ] && command -v ss >/dev/null 2>&1; then
    for PORT in 80 8010; do
        if ss -tulpn 2>/dev/null | grep -q ":${PORT} "; then
            echo "[!] WARNING: Port ${PORT} is already in use on this machine:"
            ss -tulpn 2>/dev/null | grep ":${PORT} " || true
            echo "    If Traefik or Portal fails to bind port ${PORT}, stop the conflicting service (e.g. nginx/apache2) and re-run."
        fi
    done
fi

if command -v curl >/dev/null 2>&1; then
    if ! curl -fsSI --connect-timeout 5 https://ghcr.io >/dev/null 2>&1; then
        echo "[!] WARNING: Cannot reach https://ghcr.io. Ensure outbound HTTPS (port 443) is allowed in your firewall/VPC."
    fi
    if ! curl -sI --connect-timeout 5 "$MLKIT_LICENSE_VERIFY_URL" >/dev/null 2>&1; then
        echo "[!] WARNING: Cannot reach license server ($MLKIT_LICENSE_VERIFY_URL). Ensure outbound HTTPS (port 443) is allowed."
    fi
fi

# 2. Resolve working directory (supports both local repo and `curl | bash` one-liner)
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
    cd "$ROOT_DIR"
elif [ ! -f "docker-compose.yml" ] && [ ! -f "docker-compose.prod.yml" ]; then
    mkdir -p mlkit-enterprise && cd mlkit-enterprise
fi

if [ "$ORCHESTRATOR_MODE" != "kubernetes" ] && [ ! -f "docker-compose.yml" ] && [ ! -f "docker-compose.prod.yml" ]; then
    echo "[+] Downloading docker-compose.yml..."
    curl -fsSL https://raw.githubusercontent.com/tensorbrew/mlkit-releases/main/enterprise-portal/docker-compose.yml -o docker-compose.yml
fi

if [ -z "$PORTAL_JWT_SECRET" ]; then
    if command -v openssl >/dev/null 2>&1; then
        PORTAL_JWT_SECRET="$(openssl rand -hex 32)"
    else
        PORTAL_JWT_SECRET="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
    fi
fi

if [ ! -f ".env" ] || [ -n "$PORTAL_BASE_DOMAIN" ]; then
    echo "[+] Writing .env configuration..."
    cat <<EOF > .env
PORTAL_DATABASE_URL=${PORTAL_DATABASE_URL}
PORTAL_JWT_SECRET=${PORTAL_JWT_SECRET}
MLKIT_LICENSE_VERIFY_URL=${MLKIT_LICENSE_VERIFY_URL}
ORCHESTRATOR_MODE=${ORCHESTRATOR_MODE}
PORTAL_BASE_DOMAIN=${PORTAL_BASE_DOMAIN}
REAPER_INTERVAL_SECONDS=${REAPER_INTERVAL_SECONDS}
EOF
else
    echo "[+] Preserving existing .env file."
fi

# 3. Build & Start Portal + Traefik
if [ "$ORCHESTRATOR_MODE" = "kubernetes" ]; then
    echo "[+] Building portal image for Kubernetes..."
    $DOCKER_CMD build -t mlkit-enterprise-portal:latest .
    echo "[!] Push mlkit-enterprise-portal:latest to your cluster registry and deploy with ORCHESTRATOR_MODE=kubernetes."
else
    COMPOSE_FILE="docker-compose.yml"
    if [ -f "docker-compose.prod.yml" ] && [ ! -f "Dockerfile" ]; then
        COMPOSE_FILE="docker-compose.prod.yml"
    elif [ -f "docker-compose.prod.yml" ] && [ "${USE_PREBUILT_IMAGE:-true}" = "true" ]; then
        COMPOSE_FILE="docker-compose.prod.yml"
    fi
    echo "[+] Starting MLKit Enterprise Portal + Traefik using ${COMPOSE_FILE}..."
    if $DOCKER_CMD compose version >/dev/null 2>&1; then
        if [ "$COMPOSE_FILE" = "docker-compose.prod.yml" ]; then
            $DOCKER_CMD compose -f "$COMPOSE_FILE" pull
            $DOCKER_CMD compose -f "$COMPOSE_FILE" up -d
        else
            $DOCKER_CMD compose -f "$COMPOSE_FILE" up -d --build
        fi
    else
        docker-compose -f "$COMPOSE_FILE" up -d
    fi
fi

PUBLIC_IP="$(curl -s ifconfig.me || echo 'localhost')"
echo "========================================================"
echo " MLKit Enterprise Portal is running!"
echo " Portal URL (direct):  http://${PUBLIC_IP}:8010"
echo " Portal URL (Traefik): http://${PORTAL_BASE_DOMAIN:-$PUBLIC_IP}"
echo " Next: Open the URL above and enter your Org License Key."
echo "========================================================"
