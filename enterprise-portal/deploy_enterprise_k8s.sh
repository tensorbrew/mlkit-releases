#!/usr/bin/env bash
set -e

echo "========================================================"
echo " Starting MLKit Enterprise Portal Deployment (Kubernetes)"
echo "========================================================"

PORTAL_JWT_SECRET=""
PORTAL_DATABASE_URL=""

while [[ "$#" -gt 0 ]]; do
    case $1 in
        --jwt-secret) PORTAL_JWT_SECRET="$2"; shift ;;
        --db-url) PORTAL_DATABASE_URL="$2"; shift ;;
        *) echo "Unknown parameter: $1"; exit 1 ;;
    esac
    shift
done

# 1. Verify kubectl and cluster connectivity
if ! command -v kubectl >/dev/null 2>&1; then
    echo "[-] Error: kubectl is not installed or not in PATH."
    exit 1
fi

if ! kubectl get nodes >/dev/null 2>&1; then
    echo "[-] Error: Cannot connect to Kubernetes cluster. Ensure your kubeconfig is active ('kubectl get nodes')."
    exit 1
fi
echo "[+] Connected to Kubernetes cluster."

# 2. Resolve working directory and manifest
if [ -n "${BASH_SOURCE[0]:-}" ] && [ -f "${BASH_SOURCE[0]}" ]; then
    SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
    ROOT_DIR="$(cd "$SCRIPT_DIR/.." && pwd)"
    MANIFEST_SRC="$ROOT_DIR/k8s/portal-deployment.yaml"
else
    MANIFEST_SRC=""
fi

mkdir -p mlkit-enterprise-k8s && cd mlkit-enterprise-k8s

if [ -n "$MANIFEST_SRC" ] && [ -f "$MANIFEST_SRC" ]; then
    cp "$MANIFEST_SRC" portal-deployment.yaml
else
    echo "[+] Downloading portal-deployment.yaml..."
    curl -fsSL https://raw.githubusercontent.com/tensorbrew/mlkit-releases/main/enterprise-portal/k8s/portal-deployment.yaml -o portal-deployment.yaml
fi

# 3. Generate/apply PORTAL_JWT_SECRET (and optional PORTAL_DATABASE_URL)
if [ -z "$PORTAL_JWT_SECRET" ]; then
    if command -v openssl >/dev/null 2>&1; then
        PORTAL_JWT_SECRET="$(openssl rand -hex 32)"
    else
        PORTAL_JWT_SECRET="$(python3 -c 'import secrets; print(secrets.token_hex(32))')"
    fi
fi

python3 - "$PORTAL_JWT_SECRET" "$PORTAL_DATABASE_URL" <<'PYEOF'
import sys

jwt_secret = sys.argv[1]
db_url = sys.argv[2]

with open("portal-deployment.yaml", "r", encoding="utf-8") as f:
    content = f.read()

content = content.replace("CHANGE_ME_TO_A_SECURE_RANDOM_STRING", jwt_secret)
if db_url:
    content = content.replace("sqlite:////data/portal.db", db_url)

with open("portal-deployment.yaml", "w", encoding="utf-8") as f:
    f.write(content)
PYEOF

# 4. Apply manifest to cluster
echo "[+] Applying portal-deployment.yaml..."
kubectl apply -f portal-deployment.yaml

echo "[+] Waiting for mlkit-enterprise-portal deployment rollout..."
kubectl rollout status deployment/mlkit-enterprise-portal -n mlkit-workspaces --timeout=180s || true

echo "========================================================"
echo " MLKit Enterprise Portal deployed to Kubernetes!"
echo " Check external LoadBalancer IP with:"
echo "   kubectl get svc mlkit-enterprise-portal -n mlkit-workspaces -w"
echo "========================================================"
