# Resilience Usecase: Timeouts, Retries, Circuit Breaking

Dieser Use-Case ist das Gegenstück zu [`faultInjection/`](../faultInjection/readme.md). Dort erzeugt
Istio Fehler, hier fängt der Sidecar des Aufrufers sie ab. Neben der Baseline ohne Regel
zeigt er vier Mechanismen, jeden an einem eigenen Service-Namen.

| Service           | Istio-Regel                                      | Wirkung                                                    |
|-------------------|--------------------------------------------------|------------------------------------------------------------|
| `backend-plain`   | keine                                            | Baseline: jeder dritte Request landet beim kaputten Pod    |
| `backend-retry`   | `VirtualService` mit `retries`                   | Fehler wird wiederholt, der Client sieht ihn nicht         |
| `backend-outlier` | `DestinationRule` mit `outlierDetection`         | kaputter Pod fliegt nach dem ersten 5xx aus dem Pool       |
| `slow-timeout`    | `VirtualService` mit `timeout: 1s`               | langsame Antwort wird nach 1s mit HTTP 504 abgebrochen     |
| `slow-pool`       | `DestinationRule` mit `connectionPool`           | Überlast wird sofort mit HTTP 503 abgewiesen               |

## Architektur

```
client (fortio + Sidecar)
  |-- backend-plain   --\
  |-- backend-retry   ----> backend-ok (2 Pods, HTTP 200) + backend-faulty (1 Pod, HTTP 500)
  |-- backend-outlier --/
  |-- slow-timeout    --\
  |-- slow-pool       ----> slow (fortio-Server, /echo?delay=<dauer>)
```

- Die drei `backend-*`-Services wählen dieselben drei nginx-Pods aus (`app: backend`).
  Zwei Pods antworten mit HTTP 200, einer immer mit HTTP 500. Der kaputte Pod hat
  absichtlich keine Readiness-Probe auf `/`. Kubernetes hält ihn als Endpoint, nur Istio
  soll ihn umgehen.
- Die beiden `slow-*`-Services zeigen auf einen fortio-Server. `/echo?delay=3s`
  antwortet nach drei Sekunden.
- Jeder Mechanismus hat einen eigenen Service-Namen. Lägen Retries und Outlier Detection
  auf demselben Host, würde die Ejection die Retries verdecken und umgekehrt.
- Alle Regeln wertet der **ausgehende** Sidecar des Clients aus. Der Client muss im Mesh
  laufen. Auch die Outlier Detection zählt pro aufrufendem Sidecar. Jeder Client erkennt
  den kaputten Pod selbst, es gibt keinen zentralen Zustand.

## Fallen

- **Istio wiederholt 503 schon ohne eigene Regel.** Ohne `retries` im `VirtualService`
  gilt eine Standard-Policy mit zwei Versuchen bei `connect-failure`, `refused-stream`,
  `unavailable`, `cancelled` und HTTP 503. Deshalb liefert der kaputte Pod hier 500:
  Mit 503 würde die Baseline den Fehler zum Teil verdecken. In eigenen Anwendungen
  bedeutet das: Eine 503-Antwort wird nicht idempotenter Requests (POST) unter
  Umständen doppelt ausgeführt. Abschalten mit `retries: { attempts: 0 }`.
- **Kein Timeout ohne Regel.** Ohne `timeout` im `VirtualService` bricht der Sidecar
  HTTP-Requests nicht ab. Der Client wartet so lange, wie er selbst es zulässt.
- **Retries und Timeout addieren sich.** `timeout` begrenzt den gesamten Request samt
  aller Retries, `perTryTimeout` jeden einzelnen Versuch. Mit `attempts: 3` und
  `perTryTimeout: 2s` braucht der Request im schlechtesten Fall 8 Sekunden (vier
  Versuche à 2s), sofern `timeout` das nicht kürzer begrenzt.
- **Retries vervielfachen Last.** Steht vor dem Backend eine Kette aus drei Services mit
  je drei Retries, kann ein einziger Request beim letzten Glied 64-mal ankommen. Retries
  gehören an eine Stelle der Kette, meist an den äußersten Aufrufer.
- **`maxEjectionPercent` begrenzt die Ejection.** Envoy schließt höchstens diesen Anteil
  der Pods aus, aber immer mindestens einen. Fallen mehr Pods aus, bleiben sie im Pool.
- **Pool-Limits gelten pro Client-Sidecar.** `maxConnections: 1` heißt eine Verbindung
  je aufrufendem Pod, nicht eine Verbindung zum Backend insgesamt. Bei zehn Client-Pods
  kommen am Backend bis zu zehn Verbindungen an.

## Voraussetzungen

- laufender Kubernetes-Cluster mit installiertem Istio (Sidecar-Injection verfügbar),
  getestet mit Istio 1.32 und Kubernetes 1.37 in kind
- `kubectl` mit gültigem Kontext auf diesen Cluster
- Zugriff auf Docker Hub für `nginxinc/nginx-unprivileged` und `fortio/fortio`

## Installation

```bash
./install.sh                          # Standard-Namespace: resilience-demo
./install.sh mein-namespace           # eigenen Namespace verwenden
```

Existiert der Namespace bereits, überspringt das Skript `00-namespace.yaml`. Der
Namespace braucht dann das Label `istio-injection: enabled`.

Führt intern aus (Platzhalter `${NAMESPACE}` in den Manifesten ersetzt `sed`):

```bash
kubectl get namespace <namespace>                       # Existenzprüfung
sed "s|\${NAMESPACE}|<namespace>|g" manifests/00-namespace.yaml | kubectl apply -f -   # nur falls Namespace neu
sed "s|\${NAMESPACE}|<namespace>|g" manifests/05-backend-configmap.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/10-backend-faulty-deployment.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/10-backend-ok-deployment.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/11-backend-services.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/15-slow-deployment.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/16-slow-services.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/20-virtualservice-retry.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/21-destinationrule-outlier.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/22-virtualservice-timeout.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/23-destinationrule-pool.yaml | kubectl apply -f -
sed "s|\${NAMESPACE}|<namespace>|g" manifests/30-client-deployment.yaml | kubectl apply -f -
kubectl -n <namespace> rollout status deployment/backend-ok --timeout=180s
kubectl -n <namespace> rollout status deployment/backend-faulty --timeout=180s
kubectl -n <namespace> rollout status deployment/slow --timeout=180s
kubectl -n <namespace> rollout status deployment/client --timeout=180s
kubectl -n <namespace> get deploy,svc,virtualservice,destinationrule
```

Der Client-Pod trägt die Annotation `proxy.istio.io/config` mit `proxyStatsMatcher`.
Istio liefert die Envoy-Zähler `upstream_rq_retry`, `outlier_detection.ejections_*`,
`upstream_rq_timeout` und `upstream_rq_pending_overflow` standardmäßig nicht aus.
`run.sh` braucht sie, um zu zeigen, was hinter den HTTP-200-Antworten passiert.

## Test ausführen

```bash
./run.sh                         # Standard-Namespace: resilience-demo
./run.sh mein-namespace          # eigenen Namespace verwenden
```

Führt intern aus (fortio im Client-Pod, danach die Envoy-Zähler des Client-Sidecars):

```bash
S=<namespace>.svc.cluster.local
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 1 -n 30 http://backend-plain.$S/
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 1 -n 30 http://backend-retry.$S/
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 1 -n 30 http://backend-outlier.$S/
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 1 -n 3 "http://slow-timeout.$S/echo?delay=200ms"
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 1 -n 3 "http://slow-timeout.$S/echo?delay=3s"
kubectl -n <namespace> exec deploy/client -c fortio -- fortio load -quiet -qps 0 -c 5 -n 30 "http://slow-pool.$S/echo?delay=500ms"
kubectl -n <namespace> exec deploy/client -c istio-proxy -- pilot-agent request GET stats | grep "outbound|80||"
```

Ausgabe eines Laufs im kind-Cluster, direkt nach der Installation:

```
==> 1. Baseline ohne Regel: 30 Requests an backend-plain (2 Pods ok, 1 Pod liefert 500)
    Code 200 : 20 (66.7 %)
    Code 500 : 10 (33.3 %)

==> 2. Retries: 30 Requests an backend-retry (VirtualService mit retries.attempts: 3)
    Code 200 : 30 (100.0 %)
    Envoy-Zähler upstream_rq_retry: 11
    Envoy-Zähler upstream_rq_retry_success: 11

==> 3. Outlier Detection: 30 Requests an backend-outlier (DestinationRule mit consecutive5xxErrors: 1)
    Code 200 : 29 (96.7 %)
    Code 500 : 1 (3.3 %)
    Envoy-Zähler outlier_detection.ejections_active: 1
    Envoy-Zähler outlier_detection.ejections_enforced_total: 1

==> 4a. Timeout: 3 Requests an slow-timeout, Backend antwortet nach 200ms
    Code 200 : 3 (100.0 %)
==> 4b. Timeout: 3 Requests an slow-timeout, Backend antwortet nach 3s
    Code 504 : 3 (100.0 %)
    Envoy-Zähler upstream_rq_timeout: 3

==> 5. Circuit Breaker: 30 Requests mit 5 parallelen Verbindungen an slow-pool (Backend braucht 500ms)
    Code 200 : 9 (30.0 %)
    Code 503 : 21 (70.0 %)
    Envoy-Zähler upstream_rq_pending_overflow: 19
```

Die fünf Tests im Einzelnen:

1. In der Baseline verteilt Round Robin die Requests auf drei Pods, jeder dritte trifft
   den kaputten.
2. Mit Retries sieht der Client nur HTTP 200. Der Retry-Zähler zeigt, dass der Fehler
   weiter auftritt. Istio schickt jeden Retry an einen anderen Pod als den
   fehlgeschlagenen (Envoy-Prädikat `previous_hosts`).
3. Bei der Outlier Detection scheitert der erste Request an den kaputten Pod, danach ist
   der Pod für 30 Sekunden ausgeschlossen. Läuft `run.sh` innerhalb dieser 30 Sekunden
   erneut, kommt gar kein 500 mehr.
4. Beim Timeout kommen die schnellen Requests durch. Die langsamen bricht der Sidecar
   nach einer Sekunde mit HTTP 504 und Response-Flag `UT` ab. Das Backend arbeitet
   trotzdem weiter, es merkt vom Abbruch nichts.
5. Der Circuit Breaker erlaubt eine Verbindung und einen wartenden Request. Die
   übrigen parallelen Requests weist der Client-Sidecar sofort mit HTTP 503 und
   Response-Flag `UO` ab, ohne das Backend zu belasten.

Die Envoy-Zähler laufen seit dem Start des Client-Pods. Nach mehreren Läufen sind sie
höher als die Zahl der Requests im aktuellen Lauf. Die Code-Zeilen von fortio und die
Zähler schwanken zwischen Läufen, weil Round Robin und Parallelität nicht
deterministisch sind.

## Troubleshooting

- **Baseline zeigt keine 500.** Prüfen, ob `backend-faulty` läuft und als Endpoint
  eingetragen ist:
  ```bash
  kubectl -n <namespace> get endpointslices -l kubernetes.io/service-name=backend-plain
  ```
- **Retries oder Timeout greifen nicht.** Sidecar am Client fehlt oder die Regel ist
  noch nicht angekommen:
  ```bash
  kubectl -n <namespace> get pod -l app=client -o jsonpath='{.items[0].spec.containers[*].name}'
  istioctl proxy-config route deploy/client -n <namespace> --name 80 -o json \
    | grep -E '"name": "(backend|slow)-|numRetries|"timeout"'
  ```
  `backend-retry` muss `numRetries: 3` zeigen, `slow-timeout` `timeout: 1s`. Alle
  anderen Routen stehen auf der Istio-Standard-Policy mit `numRetries: 2` und ohne
  Timeout (`0s`).
- **Envoy-Zähler fehlen.** Die Annotation `proxy.istio.io/config` wirkt nur beim
  Pod-Start. Nach einer Änderung den Client neu starten:
  ```bash
  kubectl -n <namespace> rollout restart deployment/client
  ```
- **Response-Flags ansehen** (`UT` Timeout, `UO` Pool-Überlauf, `URX` Retries
  ausgeschöpft): Im Access-Log des Client-Sidecars, sofern Access-Logging aktiv ist:
  ```bash
  kubectl -n <namespace> logs deploy/client -c istio-proxy --tail=20
  ```

## Aufräumen

```bash
./uninstall.sh                   # Standard-Namespace: resilience-demo
./uninstall.sh mein-namespace    # eigenen Namespace verwenden
```

Entfernt nur die Ressourcen dieses Usecases, der Namespace bleibt bestehen. Zum
vollständigen Entfernen:

```bash
kubectl delete namespace <namespace>   # z.B. resilience-demo
```
