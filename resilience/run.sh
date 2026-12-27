#!/usr/bin/env bash
set -euo pipefail

NAMESPACE="${1:-resilience-demo}"
SUFFIX="${NAMESPACE}.svc.cluster.local"

# fortio load im Client-Pod: -qps 0 = so schnell wie möglich, -c = parallele
# Verbindungen, -n = Anzahl Requests. fortio schreibt das Ergebnis auf stderr,
# ausgegeben werden nur die Statuscode-Zeilen.
load() {
  local conns="$1" calls="$2" url="$3"
  kubectl -n "${NAMESPACE}" exec deploy/client -c fortio -- \
    fortio load -quiet -qps 0 -c "${conns}" -n "${calls}" "${url}" 2>&1 \
    | grep -E '^Code ' | sed 's/^/    /' || true
}

# Envoy-Zähler des Client-Sidecars für einen Ziel-Service. Die Zähler sind seit
# dem Pod-Start kumuliert, nach einem zweiten Lauf von run.sh also höher.
stats() {
  local service="$1" pattern="$2"
  kubectl -n "${NAMESPACE}" exec deploy/client -c istio-proxy -- \
    pilot-agent request GET stats 2>/dev/null \
    | grep -F "outbound|80||${service}.${SUFFIX}" | grep -E "${pattern}" \
    | sed 's/^.*\.local;\./    Envoy-Zähler /' || true
}

echo "==> 1. Baseline ohne Regel: 30 Requests an backend-plain (2 Pods ok, 1 Pod liefert 500)"
load 1 30 "http://backend-plain.${SUFFIX}/"
echo "    Erwartung: etwa ein Drittel HTTP 500"

echo
echo "==> 2. Retries: 30 Requests an backend-retry (VirtualService mit retries.attempts: 3)"
load 1 30 "http://backend-retry.${SUFFIX}/"
stats backend-retry 'upstream_rq_retry(_success)?:'
echo "    Erwartung: alle HTTP 200, die Fehler zeigt nur noch der Retry-Zähler"

echo
echo "==> 3. Outlier Detection: 30 Requests an backend-outlier (DestinationRule mit consecutive5xxErrors: 1)"
load 1 30 "http://backend-outlier.${SUFFIX}/"
stats backend-outlier 'outlier_detection\.ejections_(enforced_total|active):'
echo "    Erwartung: höchstens ein HTTP 500, danach ist der kaputte Pod für 30s ausgeschlossen"

echo
echo "==> 4a. Timeout: 3 Requests an slow-timeout, Backend antwortet nach 200ms"
load 1 3 "http://slow-timeout.${SUFFIX}/echo?delay=200ms"
echo "==> 4b. Timeout: 3 Requests an slow-timeout, Backend antwortet nach 3s"
load 1 3 "http://slow-timeout.${SUFFIX}/echo?delay=3s"
stats slow-timeout 'upstream_rq_timeout:'
echo "    Erwartung: 4a HTTP 200, 4b HTTP 504 nach je 1s (VirtualService timeout: 1s)"

echo
echo "==> 5. Circuit Breaker: 30 Requests mit 5 parallelen Verbindungen an slow-pool (Backend braucht 500ms)"
load 5 30 "http://slow-pool.${SUFFIX}/echo?delay=500ms"
stats slow-pool 'upstream_rq_pending_overflow:'
echo "    Erwartung: ein Teil HTTP 200, der Rest sofort HTTP 503 (maxConnections: 1, http1MaxPendingRequests: 1)"
