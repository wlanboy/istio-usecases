#!/usr/bin/env bash
set -euo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
MANIFESTS_DIR="${SCRIPT_DIR}/manifests"
NAMESPACE="${1:-egress-lockdown-demo}"

render() {
  # Host und Port nur ersetzen, damit das Manifest gueltiges YAML bleibt:
  # geloescht wird ueber den festen Namen, nicht ueber Host oder Port.
  sed \
    -e "s|\${NAMESPACE}|${NAMESPACE}|g" \
    -e "s|\${ALLOWED_HOST}|git.gmk.lan|g" \
    -e "s|\${ALLOWED_PORT}|3300|g" \
    "$1"
}

if ! kubectl get namespace "${NAMESPACE}" >/dev/null 2>&1; then
  echo "==> Namespace '${NAMESPACE}' existiert nicht, nichts zu tun"
  exit 0
fi

echo "==> Entferne Ressourcen dieses Usecases (Sidecar, ServiceEntry, nginx-Deployment/-Service/-ConfigMap) aus Namespace '${NAMESPACE}'"
for f in $(ls -r "${MANIFESTS_DIR}"/*.yaml); do
  [[ "$(basename "${f}")" == "00-namespace.yaml" ]] && continue
  render "${f}" | kubectl delete -f - --ignore-not-found
done

echo "==> Fertig. Der Namespace '${NAMESPACE}' selbst wurde NICHT gelöscht"
echo "    (könnte auch von anderen Usecases mitgenutzt werden)."
echo "    Zum vollständigen Entfernen: kubectl delete namespace ${NAMESPACE}"
