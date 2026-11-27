#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFESTS_DIR="${SCRIPT_DIR}/manifests"
NAMESPACE="${1:-egress-lockdown-demo}"
# Per ServiceEntry freigegebenes externes Ziel (TLS). Default ist die interne
# Forgejo-Instanz git.gmk.lan:3300; ausserhalb dieses Netzes eigenen Host angeben.
ALLOWED_HOST="${2:-git.gmk.lan}"
ALLOWED_PORT="${3:-3300}"

if ! [[ "${ALLOWED_PORT}" =~ ^[0-9]+$ ]] || (( ALLOWED_PORT < 1 || ALLOWED_PORT > 65535 )); then
  echo "Fehler: Port '${ALLOWED_PORT}' ist keine gueltige Portnummer (1-65535)" >&2
  exit 1
fi

render() {
  sed \
    -e "s|\${NAMESPACE}|${NAMESPACE}|g" \
    -e "s|\${ALLOWED_HOST}|${ALLOWED_HOST}|g" \
    -e "s|\${ALLOWED_PORT}|${ALLOWED_PORT}|g" \
    "$1"
}

if kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
  echo "==> Namespace '${NAMESPACE}' existiert bereits, Erstellung wird übersprungen"
else
  echo "==> Erstelle Namespace '${NAMESPACE}'"
  render "${MANIFESTS_DIR}/00-namespace.yaml" | kubectl apply -f -
fi

echo "==> Wende restliche Manifeste an (nginx-Testziel, Sidecar mit REGISTRY_ONLY, ServiceEntry-Ausnahme für ${ALLOWED_HOST}:${ALLOWED_PORT}) in Namespace '${NAMESPACE}'"
for f in "${MANIFESTS_DIR}"/*.yaml; do
  [[ "$(basename "${f}")" == "00-namespace.yaml" ]] && continue
  render "${f}" | kubectl apply -f -
done

echo "==> Warte auf nginx-Deployment"
kubectl -n "${NAMESPACE}" rollout status deployment/nginx --timeout=90s

echo "==> Fertig. Ressourcen in Namespace '${NAMESPACE}':"
kubectl -n "${NAMESPACE}" get deployment,service,sidecar,serviceentry
