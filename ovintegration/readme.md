# OpenShift-Integration Usecase (OVN-Kubernetes)

Installiert **Open-Source-Istio** (Upstream-Helm-Charts von `istio-release.storage.googleapis.com`,
**nicht** der Red-Hat-Operator "OpenShift Service Mesh") auf einem OpenShift-Cluster mit
OVN-Kubernetes als Standard-SDN, und zeigt die dafür nötige OpenShift-spezifische
Konfiguration: SCC-Rechte, `istio-cni` statt privilegierter Init-Container, sowie die
Anbindung eines Istio Ingress Gateway an eine **OpenShift Route** statt (oder zusätzlich zu)
einem `LoadBalancer`-Service.

## Warum das nicht einfach `helm install --set profile=openshift` ist

Die Istio-eigene Doku ([`install-OpenShift.md`](https://github.com/istio/istio/blob/master/manifests/charts/install-OpenShift.md),
[istio.io/.../platform-setup/openshift](https://istio.io/latest/docs/setup/platform-setup/openshift/))
nennt durchgängig `--set profile=openshift`. Das stimmt für `istioctl install` (dort ist
`openshift` ein **IstioOperator-Profil**, das intern `global.platform: openshift` setzt), ist
für **rohe Helm-Charts** (`helm install ...`) aber inzwischen veraltet/falsch: geprüft gegen
den aktuellen Chart-Quellcode (u. a. Release 1.31.0) gibt es dort **keine**
`files/profile-openshift.yaml` mehr. Der Helm-Wert `profile=openshift` führt zu
`Error: unknown profile "openshift"` und bricht die Installation ab. Der tatsächlich
existierende, wirksame Wert heißt **`platform=openshift`** (lädt
`files/profile-platform-openshift.yaml` in jedem Chart). Alle Skripte hier verwenden deshalb
`--set platform=openshift`. (Stand September 2026 ist `install-OpenShift.md` in
`istio/istio@master` selbst noch inkonsistent: es zeigt weiterhin `--set profile=openshift`
gegen lokale Chart-Pfade, obwohl `files/profile-openshift.yaml` im selben Chart nicht mehr
existiert.)

`platform=openshift` setzt u. a.:

- `pilot.cni.enabled=true`, `cni.provider=multus`, `cni.chained=false`: Traffic-Redirection
  läuft über den `istio-cni`-DaemonSet statt über einen privilegierten `istio-init`
  Init-Container in jedem Pod (OpenShift verbietet Pods sonst `NET_ADMIN`/`NET_RAW` per SCC).
- `cni.cniBinDir=/var/lib/cni/bin`, `cni.cniConfDir=/etc/cni/multus/net.d`: die auf OpenShift
  per Multus verwalteten CNI-Pfade statt der Kubernetes-Standardpfade.
- `seLinuxOptions.type=spc_t` für die `istio-cni`-DaemonSet-Pods.
- `trustedZtunnelNamespace=kube-system` (nur für Ambient relevant) und
  `pilot.terminationMessagePolicy=FallbackToLogsOnError`.

Das `--set pilot.cni.enabled=true` beim `istiod`-Install in `install-istio.sh` ist durch
`platform=openshift` also bereits abgedeckt; es steht nur zur Lesbarkeit explizit da.

**Ausblick nftables:** Auf `istio/istio@master` setzt das OpenShift-Plattformprofil seit
[istio/istio#61432](https://github.com/istio/istio/pull/61432) (gemergt 2026-08-25) zusätzlich
`global.nativeNftables: true`. Ab dem nächsten Minor-Release nach 1.31 schreibt `istio-cni` auf
OpenShift dann native nftables-Regeln statt iptables-Regeln. 1.31.x enthält das noch nicht.
Wer es dort schon will, setzt `--set global.nativeNftables=true`; später geht der Weg zurück
per `=false`.

## Architektur

```
Client (extern)
    |
    | HTTPS (Route, edge-terminiert am OpenShift-Router)
    v
OpenShift Router (HAProxy)  --Route "ovintegration-<namespace>" in istio-system--
    |
    | HTTP (Route -> Service-Port http2 = 80, targetPort 80)
    v
Service istio-ingressgateway (ClusterIP, Namespace istio-system)
    |
    v
Istio Ingress Gateway (Envoy, Pod-Label istio=ingressgateway) --- Gateway "ovintegration-gateway" (hosts: "*")
    |
    | VirtualService "ovintegration-nginx" routet auf Service nginx.<namespace>
    v
nginx-Pod (Namespace <namespace>, mit Istio-Sidecar)


Node-Ebene (einmalig pro Cluster):
  Pod-Erstellung --Multus liest Annotation k8s.v1.cni.cncf.io/networks: default/istio-cni--
       |          (automatisch vom Sidecar-Injector gesetzt, wenn pilot.cni.provider=multus)
       v
  istio-cni-node DaemonSet (privilegiert, 1 Pod/Node, Namespace kube-system)
       |
       v
  richtet iptables-Redirect (nach 1.31: nftables) im Pod-Netns ein, OHNE dass der App-Pod selbst privilegiert sein muss
```

- Die **OpenShift Route** liegt zwingend im selben Namespace wie der referenzierte Service
  (`istio-ingressgateway`), also in `istio-system`, unabhängig davon, in welchem Namespace
  der Demo-Workload (`nginx`) läuft. Mehrere Demo-Namespaces teilen sich denselben Gateway/
  Router und unterscheiden sich nur durch eigene `Route`/`Gateway`/`VirtualService`-Objekte.
- Das Istio-`Gateway`-Objekt selektiert die Ingress-Gateway-Pods über das Label `istio:
  ingressgateway` (**nicht** `istio: istio-ingressgateway`). Der `istio/gateway`-Helm-Chart
  leitet dieses Label aus dem Release-Namen ab und entfernt dabei automatisch das Präfix
  `istio-` (`gateway.selectorLabels` in `_helpers.tpl`: `istio: {{ ... | trimPrefix "istio-"
  }}`). Bei `helm install istio-ingressgateway istio/gateway` (siehe `install-istio.sh`) sind
  die tatsächlichen Pod-Labels also `app: istio-ingressgateway`, `istio: ingressgateway`. Ein
  falscher Selector-Wert `istio: istio-ingressgateway` matcht keinen Pod und fällt nicht beim
  Installieren auf, sondern erst beim Testen (`run.sh` liefert dann 503 vom Router, siehe
  Troubleshooting).
- Der Ingress-Gateway-Service läuft hier bewusst als `ClusterIP` (nicht `LoadBalancer`):
  die externe Erreichbarkeit kommt bereits vom OpenShift-Router/der Route, ein zusätzlicher
  Cloud-Loadbalancer ist nicht nötig, relevant gerade bei On-Prem-/Bare-Metal-OpenShift auf
  OVN-Kubernetes ohne Cloud-Provider-Integration.
- `istio-cni` ersetzt den privilegierten `istio-init`-Init-Container durch einen einzelnen
  privilegierten DaemonSet-Pod pro Node (Namespace `kube-system`, analog zu OVN-Kubernetes'
  eigenen Node-Komponenten). Auf OpenShift wird er dafür **nicht** als "chained" CNI-Plugin
  in die bestehende OVN-Kubernetes-Konfiguration eingehängt (das verbietet OpenShift), sondern
  über **Multus** als eigenständiges `NetworkAttachmentDefinition` aufgerufen. Der
  Sidecar-Injector setzt dafür automatisch die Pod-Annotation
  `k8s.v1.cni.cncf.io/networks: default/istio-cni` (`pilot.cni.provider=multus`); das
  `NetworkAttachmentDefinition` selbst legt der `istio/cni`-Chart in `default` an. Keine
  manuelle Namespace-Konfiguration nötig, denn Multus erlaubt auch mit `namespaceIsolation`
  jedem Pod den Zugriff auf NADs aus `default`. Ältere Anleitungen wie istio.io bis ca. 1.9
  und viele Blogposts verlangen noch ein eigenes `istio-cni`-NAD in jedem App-Namespace; das ist mit
  den aktuellen Charts überholt.
- OVN-Kubernetes selbst bleibt die primäre CNI für Pod-IP-Vergabe und Kubernetes-`NetworkPolicy`;
  `istio-cni` hängt sich nur zusätzlich ein, um im Pod-Netzwerk-Namespace die iptables-Regeln
  für den Envoy-Sidecar zu setzen. Eigene `NetworkPolicy`-Objekte (OVN-Kubernetes wertet diese
  nativ aus) müssen weiterhin Traffic zu `istiod` (Port 15012, 15017) und zwischen Sidecars
  erlauben, falls im Cluster ein restriktives Default-Deny gilt. Das ist unabhängig von Istio
  und betrifft jede Mesh-Installation auf einem Cluster mit aktiven `NetworkPolicy`-Objekten.

## Voraussetzungen

- OpenShift-Cluster mit Cluster-Admin-Rechten (für `oc adm policy`, CRDs, DaemonSet in
  `kube-system`) und OVN-Kubernetes als Netzwerk-Plugin. OpenShift SDN ist seit 4.15 bei
  Neuinstallationen nicht mehr wählbar und seit 4.17 entfernt; ab 4.17 ist OVN-Kubernetes
  also immer gesetzt.
- `oc` mit gültigem Kontext auf diesen Cluster (`oc whoami`, `oc get clusterversion`).
- `helm` >= 3.x lokal installiert.
- Kein bereits installiertes Red Hat OpenShift Service Mesh (Operator) im selben Cluster,
  kollidiert mit einer parallelen Open-Source-Istio-Installation (gleiche CRDs/Webhooks).
- Ab OpenShift 4.19 auch keine OpenShift-eigene Gateway-API-Nutzung. Sobald jemand eine
  `GatewayClass` mit `controllerName: openshift.io/gateway-controller/v1` anlegt, installiert
  der Ingress Operator selbstständig OpenShift Service Mesh 3.x (eigenes istiod in
  `openshift-ingress`). Das bringt dieselben Istio-CRDs mit, die hier `istio-base` per Helm
  verwaltet. Prüfen mit `oc get gatewayclass`. Die Gateway-API-CRDs selbst verwaltet ab 4.19
  der Ingress Operator; `istio-base` installiert sie nicht, daran ändert sich hier nichts.

## Installation

### 1. Istio-Plattform installieren (einmalig pro Cluster)

```bash
./install-istio.sh
```

Führt intern aus:

```bash
helm repo add istio https://istio-release.storage.googleapis.com/charts
helm repo update istio

oc create namespace istio-system                                    # falls nicht vorhanden
oc adm policy add-scc-to-group anyuid system:serviceaccounts:istio-system

helm upgrade --install istio-base istio/base -n istio-system \
  --set platform=openshift --wait

helm upgrade --install istio-cni istio/cni -n kube-system \
  --set platform=openshift
oc adm policy add-scc-to-user privileged -z istio-cni -n kube-system
oc -n kube-system rollout status daemonset/istio-cni-node --timeout=120s

helm upgrade --install istiod istio/istiod -n istio-system \
  --set platform=openshift --set pilot.cni.enabled=true --wait

helm upgrade --install istio-ingressgateway istio/gateway -n istio-system \
  --set platform=openshift --set service.type=ClusterIP --wait
```

**Warum `anyuid`-SCC?** Der Sidecar-Injector fällt nur dann auf die feste UID `1337` zurück,
wenn er sie nicht anders bestimmen kann (`ProxyUID | default "1337"` im
Sidecar-Injection-Template). Seit Istio 1.20 liest `GetProxyIDs()` im Injection-Webhook
zunächst die OpenShift-Namespace-Annotation `openshift.io/sa.scc.uid-range` (die jedes normal
angelegte Project/Namespace automatisch bekommt) und verwendet das Maximum dieser Range als
`runAsUser`/`runAsGroup`. Dadurch bleibt der Sidecar i. d. R. bereits innerhalb der von
`restricted-v2` erlaubten `MustRunAsRange`, ohne `anyuid` ("Improved usage on OpenShift
clusters by removing the need to grant the `anyuid` SCC privilege", Istio-1.20-Release-Notes).
`anyuid` ist hier trotzdem als Sicherheitsnetz drin: die automatische Range-Erkennung greift
nur, wenn der Namespace tatsächlich diese Standard-Annotation trägt (z. B. nicht bei
Namespaces mit abweichender Custom-SCC, siehe
[istio/istio#61791](https://github.com/istio/istio/issues/61791)); mit `anyuid` klappt es
unabhängig davon. Ohne eine der beiden Varianten werden Pods mit `unable to validate against
any security context constraint` abgelehnt.

**Warum `privileged`-SCC nur für `istio-cni`?** Nur der `istio-cni-node`-DaemonSet braucht
echte Node-Rechte (fremde Pod-Netzwerk-Namespaces umkonfigurieren). Der Container selbst
läuft laut Chart zwar mit `privileged: false`, braucht aber UID 0, `hostPath`-Mounts,
SELinux-Typ `spc_t` und die Capabilities `NET_ADMIN`, `NET_RAW`, `SYS_ADMIN`, `SYS_PTRACE`,
`DAC_OVERRIDE`. Keine andere Standard-SCC erlaubt diese Kombination, deshalb `privileged`.
Wer es enger will, baut sich eine eigene SCC mit genau diesen Rechten. Alle anderen
Istio-Komponenten kommen mit `anyuid` aus. Das ist der ganze Sinn von `istio-cni`: die
elevated privileges wandern aus jedem einzelnen App-Pod in einen einzigen, zentral
kontrollierten DaemonSet.

`oc adm policy add-scc-to-group` und `add-scc-to-user` ändern die SCC-Objekte nicht. Sie legen
RBAC-Bindings namens `system:openshift:scc:<scc>` an, eine ClusterRoleBinding oder, bei
`-z ... -n ...`, eine RoleBinding im Namespace. `oc get scc <name> -o yaml` zeigt diese
Vergaben deshalb nicht an, siehe Troubleshooting.

### 1b. Alternative: Istio Ingress Gateway als alleinigen Eingang, TLS am Envoy (optional)

```bash
./install-istio-passthrough.sh
```

Baut auf Schritt 1 auf (führt dieselben Helm-Installationen erneut/idempotent aus) und schaltet
zusätzlich frei, was [`wildcard-ingress.md`](wildcard-ingress.md) und
[`custom-ca-tls.md`](custom-ca-tls.md) als manuelle Schritte beschreiben:

- Patcht `ingresscontroller/default` auf `routeAdmission.wildcardPolicy: WildcardsAllowed`
  (Cluster-weite Änderung).
- Legt ein selbstsigniertes Wildcard-Zertifikat (`*.<apps-domain>`) als Secret
  `ovintegration-gateway-cert` in `istio-system` an (nur für Demo-Zwecke; existiert das Secret
  bereits, z. B. mit einem echten CA-Zertifikat, wird es nicht überschrieben).
- Legt ein zentrales `Gateway` `ovintegration-gateway-tls` (HTTPS, Port 443, `credentialName`
  auf dieses Secret) sowie eine Wildcard-`Route` `istio-ingressgateway-wildcard`
  (`termination: passthrough`) an, beide in `istio-system`
  (Manifeste in `manifests-passthrough/`).

Danach terminiert Envoy TLS für `*.<apps-domain>` selbst; der Router leitet nur noch per SNI
durch. Damit ein per `./install.sh <namespace>` installierter Demo-Usecase über dieses zentrale
Gateway erreichbar wird (statt nur über seine eigene per-Namespace Route), muss dessen
`VirtualService` zusätzlich `gateways: [istio-system/ovintegration-gateway-tls]` referenzieren,
siehe `custom-ca-tls.md` Schritt 3. Ist optional - ohne diesen Schritt funktioniert der
Demo-Usecase weiterhin unverändert über seinen eigenen Hostnamen (Schritt 2 unten).

### 2. Demo-Usecase installieren (pro Namespace, wiederholbar)

```bash
./install.sh                          # Standard-Namespace: ovintegration-demo
./install.sh mein-namespace           # eigenen Namespace verwenden
```

Legt (falls noch nicht vorhanden) den Namespace mit `istio-injection: enabled` an, vergibt
`anyuid`-SCC für dessen ServiceAccounts, deployt ein `nginx` als Testziel und legt
`Gateway`/`VirtualService` (im Demo-Namespace) sowie eine `Route` (zwingend in `istio-system`,
da sie auf den dortigen `istio-ingressgateway`-Service zeigt) an. Die Route bekommt **keinen**
festen Hostnamen. OpenShift vergibt automatisch einen unter der Cluster-Wildcard-Domain
(`<name>-<namespace>.apps.<cluster-domain>`), das Skript liest ihn zurück und gibt ihn aus.
Der `VirtualService` referenziert zusätzlich immer `istio-system/ovintegration-gateway-tls`
(siehe Schritt 1b); ohne `install-istio-passthrough.sh` existiert dieses Gateway einfach nicht
und die Referenz bleibt wirkungslos.

Existiert der Namespace bereits, wird `00-namespace.yaml` übersprungen; alle anderen
Manifeste werden trotzdem (erneut) appliziert.

## Test ausführen

```bash
./run.sh                         # Standard-Namespace: ovintegration-demo
./run.sh mein-namespace          # eigenen Namespace verwenden
```

Testet **Weg A** immer: den Hostnamen der eigenen Route aus `istio-system`, `curl -k https://...`,
prüft HTTP-Status 200 **und** den Response-Header `server: istio-envoy`. Letzterer beweist, dass
die Antwort tatsächlich durch den Istio-Ingress-Gateway-Envoy (und nicht direkt von nginx)
gelaufen ist. Der OpenShift-Router selbst fälscht/entfernt diesen Header nicht.

Wurde zusätzlich [`./install-istio-passthrough.sh`](#1b-alternative-istio-ingress-gateway-als-alleinigen-eingang-tls-am-envoy-optional)
ausgeführt, testet `run.sh` automatisch auch **Weg B**: einen frei erfundenen Testhost
(`<namespace>-passthrough.<apps-domain>`, bewusst ohne eigene Route) über die Wildcard-Route
`istio-ingressgateway-wildcard`, bei der TLS erst am Envoy terminiert (`termination: passthrough`).
Dafür muss `manifests/21-virtualservice.yaml` (bereits Teil von `install.sh`) auch an
`istio-system/ovintegration-gateway-tls` gebunden sein - ist per Default der Fall.

## Troubleshooting

**`Error: unknown profile "openshift"` beim `helm install`.** `profile=openshift` statt
`platform=openshift` verwendet, siehe Abschnitt oben. Betrifft auch `istioctl`-Beispiele, die
1:1 auf Helm übertragen wurden.

**Pods in `istio-system`/Demo-Namespace bleiben im Status `Pending`/`CrashLoopBackOff`,
Events zeigen `unable to validate against any security context constraint`.**
`anyuid`-SCC fehlt für die ServiceAccounts des betroffenen Namespace. Prüfen mit:
```bash
oc adm policy who-can use scc anyuid | grep <namespace>
oc get clusterrolebinding system:openshift:scc:anyuid -o jsonpath='{.subjects}'
oc get pod <pod> -n <namespace> -o jsonpath='{.metadata.annotations.openshift\.io/scc}'
oc describe pod <pod> -n <namespace> | grep -A5 Events
```
Nachträglich vergeben: `oc adm policy add-scc-to-group anyuid system:serviceaccounts:<namespace>`.

**`istio-cni-node`-DaemonSet-Pods starten nicht / `0/<n>` Ready.**
`privileged`-SCC fehlt für die ServiceAccount `istio-cni` in `kube-system`. Prüfen mit:
```bash
oc -n kube-system get rolebinding system:openshift:scc:privileged -o jsonpath='{.subjects}'
oc -n kube-system get pods -l k8s-app=istio-cni-node
oc -n kube-system describe daemonset istio-cni-node | grep -A5 Events
```

**App-Pod hängt in `ContainerCreating`, `istio-proxy`-Container fehlt komplett oder Pod
hängt mit `network: plugin type="istio-cni" failed`.** Multus findet das
`NetworkAttachmentDefinition` `istio-cni` nicht (liegt standardmäßig im Namespace `default`
und wird per `k8s.v1.cni.cncf.io/networks: default/istio-cni`-Annotation referenziert. Diese
Annotation setzt der Sidecar-Injector automatisch, sofern `pilot.cni.provider=multus` beim
`istiod`-Install gesetzt war). Prüfen mit:
```bash
oc get network-attachment-definitions.k8s.cni.cncf.io -A
oc get pod <pod> -n <namespace> -o jsonpath='{.metadata.annotations.k8s\.v1\.cni\.cncf\.io/networks}'
```

**`curl` auf die Route liefert `503 Service Unavailable` vom Router (nicht von Envoy).**
Der `istio-ingressgateway`-Service/-Pod ist nicht bereit oder die Route zeigt auf den falschen
Port. Prüfen mit:
```bash
oc -n istio-system get pods -l app=istio-ingressgateway
oc -n istio-system get route ovintegration-<namespace> -o yaml
```

**`curl` liefert `404`/`503` von Envoy selbst (Status-Header zeigt bereits `server:
istio-envoy`), obwohl Pods und Route laut `oc get` in Ordnung sind.** Das `Gateway`-Objekt
selektiert keine Pods, weil `spec.selector` nicht mit den tatsächlichen Pod-Labels des
Ingress-Gateway-Deployments übereinstimmt (häufigste Ursache: falscher Wert wie `istio:
istio-ingressgateway` statt des vom Helm-Chart aus dem Release-Namen abgeleiteten `istio:
ingressgateway`, siehe Architektur-Abschnitt oben). Prüfen mit:
```bash
oc -n istio-system get pods -l istio=ingressgateway --show-labels
oc -n <namespace> get gateway ovintegration-gateway -o jsonpath='{.spec.selector}'
```
Stimmen die Labels aus der ersten Zeile nicht mit dem Selector aus der zweiten überein, ist
das die Ursache. `20-gateway.yaml` entsprechend anpassen.

**`curl` liefert HTTP 200, aber ohne `server: istio-envoy`.** Die Route hat direkt auf ein
Ziel geroutet, das nicht der Ingress-Gateway ist (z. B. falscher Service-Name in
`22-route.yaml`), oder ein anderes Gateway/eine andere Route im Cluster hat Vorrang.

## Weiterführend

Die Basis-Installation deckt nur den einen Demo-Hostnamen ab und terminiert TLS am Router mit
dessen Default-Zertifikat. Für die nächsten Ausbaustufen:

- [`wildcard-ingress.md`](wildcard-ingress.md): den Istio Ingress Gateway zum alleinigen
  externen Eingang des Clusters machen (Wildcard-Route statt Route pro Namespace).
- [`custom-ca-tls.md`](custom-ca-tls.md): TLS mit einem von der eigenen Sub-CA ausgestellten
  Zertifikat direkt am Envoy (statt am Router) terminieren.
- `./install-istio-passthrough.sh` automatisiert die Kombination aus beiden Dokumenten
  (Wildcard-Route + TLS-Terminierung am Envoy), siehe Schritt 1b oben.
- [`egress-gateway/egress-gateway.md`](egress-gateway/egress-gateway.md): ausgehenden Traffic
  über einen Istio Egress Gateway führen und mit OVN-Kubernetes `EgressFirewall`/`EgressIP`
  erzwingen bzw. auf eine feste Quell-IP legen.

## Aufräumen

```bash
./uninstall.sh                   # Demo-Usecase, Standard-Namespace: ovintegration-demo
./uninstall.sh mein-namespace    # eigenen Namespace verwenden
```

Entfernt Route, Gateway, VirtualService und nginx-Deployment/-Service/-ConfigMap. Der
Namespace selbst sowie die Istio-Plattform bleiben bestehen (könnten von weiteren
Demo-Namespaces mitgenutzt werden).

```bash
./uninstall-istio-passthrough.sh # falls Schritt 1b genutzt wurde: Wildcard-Route, zentrales
                                  # TLS-Gateway, Zertifikat-Secret und die Aenderung am
                                  # IngressController entfernen (Basis-Plattform bleibt bestehen)
```

```bash
./uninstall-istio.sh             # komplette Istio-Plattform entfernen (alle Demo-Namespaces vorher aufraeumen!)
```

Entfernt alle Helm-Releases (`istio-ingressgateway`, `istiod`, `istio-cni`, `istio-base`) und
die vergebenen SCC-Bindings. CRDs bleiben laut Helm-Konvention bewusst erhalten (siehe
Skript-Ausgabe für den manuellen vollständigen Cleanup inkl. CRDs und Namespace).
