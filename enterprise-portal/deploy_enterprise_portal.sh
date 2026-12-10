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

# 2. Generate .env if missing or if secret provided
SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
cd "$ROOT_DIR"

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
    docker build -t mlkit-enterprise-portal:latest .
    echo "[!] Push mlkit-enterprise-portal:latest to your cluster registry and deploy with ORCHESTRATOR_MODE=kubernetes."
else
    COMPOSE_FILE="docker-compose.yml"
    COMPOSE_ACTION="up -d --build"
    if [ -f "docker-compose.prod.yml" ] && [ ! -f "Dockerfile" ]; then
        COMPOSE_FILE="docker-compose.prod.yml"
        COMPOSE_ACTION="pull && docker compose -f docker-compose.prod.yml up -d"
    elif [ -f "docker-compose.prod.yml" ] && [ "${USE_PREBUILT_IMAGE:-true}" = "true" ]; then
        COMPOSE_FILE="docker-compose.prod.yml"
        COMPOSE_ACTION="up -d"
    fi
    echo "[+] Starting MLKit Enterprise Portal + Traefik using ${COMPOSE_FILE}..."
    if docker compose version >/dev/null 2>&1; then
        if [ "$COMPOSE_FILE" = "docker-compose.prod.yml" ]; then
            docker compose -f "$COMPOSE_FILE" pull
            docker compose -f "$COMPOSE_FILE" up -d
        else
            docker compose -f "$COMPOSE_FILE" up -d --build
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
