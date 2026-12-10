# Deploying MLKit Enterprise Portal on Kubernetes (GKE, EKS, AKS)

This manifest works across **GCP GKE**, **AWS EKS**, **Azure AKS**, and on-prem Kubernetes clusters.

## 1. Update Secrets
Edit `PORTAL_JWT_SECRET` (and optionally `PORTAL_DATABASE_URL` if using Cloud SQL / RDS / Azure PostgreSQL) in `k8s/portal-deployment.yaml`.

## 2. Apply Manifests
```bash
kubectl apply -f k8s/portal-deployment.yaml
```

## 3. Get External Portal URL
```bash
kubectl get svc mlkit-enterprise-portal -n mlkit-workspaces -w
```
Open the `EXTERNAL-IP` in your browser to complete the Org Admin setup with your `tb_live_...` license key.

## Notes
- **Dedicated Per-User Compute:** Enable Cluster Autoscaler (or GKE Autopilot / EKS Karpenter) so new nodes spin up automatically as developers launch workspaces and scale down when the Reaper stops idle Pods.
- **GPU Workspaces:** Ensure your cluster has a GPU node pool with the NVIDIA device plugin (`nvidia.com/gpu`) if you enable GPUs under **Infra & Quotas**.
