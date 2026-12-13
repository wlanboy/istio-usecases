# Umstellung im laufenden Betrieb

Diese Anleitung stellt eine bestehende Istio-Installation auf die neuen Quellen um, ohne dass
Traffic ausfällt. Was sich geändert hat und welche Versionen betroffen sind, steht in der
[readme.md](readme.md).

Die Umstellung hat zwei Teile, die man getrennt erledigen kann:

1. **Quelle umstellen, Version behalten.** Helm-Repo und Image-Hub zeigen danach auf die neuen
   Adressen. Das muss vor dem 16.12.2026 passieren.
2. **Version anheben.** Das ist nur nötig, wenn man auf 1.31 oder neuer will, und hat keinen
   Termin.

Die Befehle gehen von den Release-Namen aus [`ovintegration/`](../ovintegration/readme.md) aus.
Bei anderen Namen die Variablen anpassen.

```bash
export ISTIO_NS=istio-system
export CNI_NS=kube-system
export NEW_HUB=docker.io/istio
```

## Was ohne Umstellung im Cluster passiert

Laufende Pods laufen nach dem 16.12. weiter, weil die Images schon auf den Nodes liegen. Ein Pod
scheitert erst, wenn ein Node das Image neu ziehen muss. Das passiert bei einem neuen Node, nach
einer Image Garbage Collection oder wenn ein Pod auf einen Node verschoben wird, der das Image
nicht hat. Der Pod bleibt dann in `ImagePullBackOff`.

Bei Sidecars entscheidet `istiod`, welches Image ein neuer Pod bekommt. Der Injector schreibt beim
Anlegen jedes Pods `<global.hub>/proxyv2:<tag>` in die Pod-Spec. Sobald `istiod` auf den neuen Hub
zeigt, bekommen alle neu angelegten Pods das neue Image, auch solche aus einem Autoscaling oder
nach einer Eviction.

Die Images sind in beiden Registries identisch. Für `pilot`, `proxyv2` und `install-cni` in
1.30.8 liefern `registry.istio.io/release` und `docker.io/istio` denselben Digest:

```bash
for img in pilot proxyv2 install-cni; do
  for hub in registry.istio.io/release docker.io/istio; do
    echo -n "${hub}/${img}:1.30.8  "
    docker buildx imagetools inspect "${hub}/${img}:1.30.8" | grep -m1 '^Digest'
  done
done
```

Ein Pod mit neuem Hub startet also denselben Code wie vorher.

## Bestandsaufnahme

Installierte Releases und Chart-Versionen:

```bash
helm list -A | grep -E 'istio|ztunnel'
```

Gesetzte Hubs, inklusive der Chart-Defaults:

```bash
helm get values istiod    -n ${ISTIO_NS} --all | grep -E '^\s*hub:'
helm get values istio-cni -n ${CNI_NS}   --all | grep -E '^\s*hub:'
helm get values ztunnel   -n ${ISTIO_NS} --all 2>/dev/null | grep -E '^hub:'
```

Pods, die noch Images aus alten Registries verwenden:

```bash
kubectl get pods -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{range .spec.initContainers[*]}{.image}{" "}{end}{range .spec.containers[*]}{.image}{" "}{end}{"\n"}{end}' \
  | grep -E 'gcr\.io/istio-release|registry\.istio\.io'
```

Wo die Ausgabe leer bleibt und alle Hubs auf `docker.io/istio` stehen, reicht Schritt 1.

## Schritt 1: Helm-Repo umstellen

Das ändert nur die lokale Helm-Konfiguration und nichts im Cluster. Es muss auf jedem Rechner und
in jeder CI-Pipeline passieren, die `helm upgrade` ausführt.

```bash
helm repo add istio https://blob.istio.io/istio-release/charts --force-update
helm repo update istio
helm search repo istio/istiod --versions | head -5
```

## Schritt 2: Image-Hub umstellen, Version behalten

Pflicht für 1.30.0 bis 1.30.8 und für jede Installation, die `global.hub` ausdrücklich auf
`gcr.io/istio-release` oder `registry.istio.io/release` gesetzt hat.

`--version` muss die installierte Version sein. Ohne `--version` nimmt Helm die neueste Version aus
dem Repo, und aus der Hub-Umstellung wird ungewollt ein Upgrade auf 1.32. Die installierte Version
liefert `helm list`:

```bash
export ISTIO_VERSION=$(helm list -n ${ISTIO_NS} -f '^istiod$' -o json | jq -r '.[0].app_version')
echo ${ISTIO_VERSION}
```

### istiod

```bash
helm upgrade istiod istio/istiod -n ${ISTIO_NS} \
  --version ${ISTIO_VERSION} --reuse-values \
  --set global.hub=${NEW_HUB} \
  --wait

kubectl -n ${ISTIO_NS} rollout status deployment/istiod
```

`helm upgrade` ersetzt die `istiod`-Pods per Rolling Update. Während des Wechsels verbinden sich
die Sidecars mit einem anderen `istiod`-Pod und behalten bis dahin ihre letzte Konfiguration.
Requests zwischen Workloads laufen weiter. Mit nur einer `istiod`-Replica antwortet der
Injection-Webhook kurz nicht, und das Anlegen neuer Pods in Namespaces mit Injection schlägt fehl,
bis `istiod` wieder bereit ist. Der Webhook steht auf `failurePolicy: Fail`. Der Chart startet
per Default genau eine Replica (`autoscaleMin: 1`). Deshalb vorher prüfen, wie viele Replicas
laufen:

```bash
kubectl -n ${ISTIO_NS} get deployment istiod -o jsonpath='{.spec.replicas}{"\n"}'
kubectl -n ${ISTIO_NS} get hpa istiod 2>/dev/null
```

Steht dort `1`, im obigen `helm upgrade` zusätzlich `--set autoscaleMin=2` mitgeben. Ohne HPA
(`autoscaleEnabled=false`) heißt der Wert `replicaCount=2`.

Ab hier bekommt jeder neu angelegte Pod sein Sidecar aus `docker.io/istio`. Prüfen lässt sich das
an der Injector-Konfiguration:

```bash
kubectl -n ${ISTIO_NS} get configmap istio-sidecar-injector -o jsonpath='{.data.values}' \
  | jq -r '.global.hub'
```

### istio-cni

```bash
helm upgrade istio-cni istio/cni -n ${CNI_NS} \
  --version ${ISTIO_VERSION} --reuse-values \
  --set global.hub=${NEW_HUB} \
  --wait

kubectl -n ${CNI_NS} rollout status daemonset/istio-cni-node
```

Der DaemonSet tauscht die Pods Node für Node. Im Sidecar-Modus sind laufende App-Pods davon nicht
betroffen, weil `istio-cni` die Netzwerkregeln nur beim Start eines Pods setzt.

### ztunnel (nur Ambient)

```bash
helm upgrade ztunnel istio/ztunnel -n ${ISTIO_NS} \
  --version ${ISTIO_VERSION} --reuse-values \
  --set hub=${NEW_HUB} \
  --wait

kubectl -n ${ISTIO_NS} rollout status daemonset/ztunnel
```

`ztunnel` hält die Verbindungen aller Ambient-Pods auf seinem Node. Beim Tausch eines
`ztunnel`-Pods brechen bestehende TCP-Verbindungen dieses Nodes ab, Clients müssen sie neu
aufbauen. Wer das vermeiden will, stellt `ztunnel` in einem Wartungsfenster um.

### istio-base

`istio/base` enthält keine Images. Der Chart muss für die Hub-Umstellung nicht angefasst werden.

## Schritt 3: Gateways und Sidecars neu starten

Laufende Pods behalten das Image aus ihrer Pod-Spec. Erst ein Neustart holt das Sidecar mit dem
neuen Hub. Seit Schritt 2 legt jeder Neustart den Pod mit `docker.io/istio` an. Den Neustart kann
man also Namespace für Namespace verteilen, er muss aber vor dem nächsten Node-Austausch
erledigt sein.

Ingress-Gateway (holt `proxyv2` ebenfalls über den Injector):

```bash
kubectl -n ${ISTIO_NS} rollout restart deployment/istio-ingressgateway
kubectl -n ${ISTIO_NS} rollout status  deployment/istio-ingressgateway
```

Namespaces mit Sidecar-Injection:

```bash
kubectl get namespaces -l istio-injection=enabled -o name
kubectl get namespaces -l istio.io/rev -o name
```

Pro Namespace:

```bash
NS=<namespace>
kubectl -n ${NS} rollout restart deployment,statefulset,daemonset
kubectl -n ${NS} rollout status  deployment --timeout=5m
```

`rollout restart` ersetzt die Pods nach der Rollout-Strategie des jeweiligen Workloads. Ob das
ohne Ausfall geht, hängt von Replicas, Readiness-Probes und PodDisruptionBudgets der Anwendung
ab, nicht von Istio. Deployments mit einer Replica sind kurz nicht erreichbar.

Pods ohne Controller (einzelne `Pod`-Objekte, Jobs) haben kein `rollout restart`. Sie bekommen den
neuen Hub, wenn man sie neu anlegt.

## Kontrolle

Keine Ausgabe heißt, dass kein Pod mehr auf die alten Registries zeigt:

```bash
kubectl get pods -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{range .spec.initContainers[*]}{.image}{" "}{end}{range .spec.containers[*]}{.image}{" "}{end}{"\n"}{end}' \
  | grep -E 'gcr\.io/istio-release|registry\.istio\.io'
```

Sidecars und `istiod` sind synchron:

```bash
istioctl proxy-status
```

## Zurück

Jede `helm upgrade`-Stufe lässt sich einzeln zurückrollen:

```bash
helm history istiod -n ${ISTIO_NS}
helm rollback istiod <revision> -n ${ISTIO_NS} --wait
```

Nach dem 16.12. führt ein Rollback auf den alten Hub zu `ImagePullBackOff` bei allen Pods, die das
Image neu ziehen müssen.

## GitOps und eigene Registry

Unter ArgoCD oder Flux überschreibt der nächste Sync die manuellen `helm upgrade`-Befehle. Dort
ändert man stattdessen das Git-Repo:

- `repoURL` der `Application` auf `https://blob.istio.io/istio-release/charts` oder
  `ghcr.io/istio/release/charts` (OCI)
- `global.hub: docker.io/istio` in den Values von `istiod` und `cni`, `hub: docker.io/istio` bei
  `ztunnel`
- `targetRevision` bleibt die installierte Version

Wer Images in eine eigene Registry spiegelt, ändert nur die Quelle des Spiegels auf
`docker.io/istio`. Der Hub im Cluster zeigt weiter auf den Spiegel, Schritt 2 entfällt. Wie das
Spiegeln geht, steht in [`ovintegration/images/images.md`](../ovintegration/images/images.md).

## Schritt 4 (optional): Version anheben

Ein Upgrade auf 1.31 oder 1.32 geht nur mit dem neuen Repo. Die Hub-Umstellung aus Schritt 2
sollte vorher erledigt sein, damit man nicht zwei Änderungen gleichzeitig testet.

Vorab prüfen, ob der Cluster bereit ist:

```bash
istioctl x precheck
```

`--reuse-values` übernimmt die Werte der installierten Release. Bei einem Versionssprung können
dabei Werte fehlen, die der neue Chart erwartet. Deshalb die eigenen Werte exportieren und als
Datei mitgeben:

```bash
helm get values istiod    -n ${ISTIO_NS} -o yaml > values-istiod.yaml
helm get values istio-cni -n ${CNI_NS}   -o yaml > values-cni.yaml
helm get values istio-ingressgateway -n ${ISTIO_NS} -o yaml > values-gateway.yaml
```

In-place-Upgrade in der Reihenfolge `base`, `cni`, `istiod`, `gateway`:

```bash
export TARGET=1.32.1

helm upgrade istio-base istio/base -n ${ISTIO_NS} --version ${TARGET} --wait
helm upgrade istio-cni  istio/cni  -n ${CNI_NS}   --version ${TARGET} -f values-cni.yaml --wait
helm upgrade istiod     istio/istiod -n ${ISTIO_NS} --version ${TARGET} -f values-istiod.yaml --wait
helm upgrade istio-ingressgateway istio/gateway -n ${ISTIO_NS} --version ${TARGET} -f values-gateway.yaml --wait
```

Danach Gateways und Sidecars wie in Schritt 3 neu starten, damit sie die neue `proxyv2`-Version
bekommen.

Für Produktion mit vielen Namespaces ist ein Canary-Upgrade mit einer zweiten `istiod`-Revision
sicherer, weil man Namespaces einzeln umzieht und das alte `istiod` als Rückweg behält. Die
Schritte stehen in der Istio-Doku unter
[Upgrade with Helm](https://istio.io/latest/docs/setup/upgrade/helm/).

Wer Release-Artefakte mit cosign prüft, braucht ab 1.31.1 den neuen Schlüssel
`https://istio.io/misc/istio-key-v2.pub`.

## Quellen

- [Istio-Blog: Retirement of GCP](https://istio.io/latest/blog/2026/retirement-of-gcp/):
  Abschalttermin, neue Adressen, Signaturschlüssel
- [Istio-Doku: Upgrade with Helm](https://istio.io/latest/docs/setup/upgrade/helm/):
  Reihenfolge beim In-place-Upgrade, Canary-Upgrade mit Revisionen, `istioctl x precheck`
- Digest-Vergleich der Images: eigene Messung am 13.12.2026 mit `docker buildx imagetools inspect`
