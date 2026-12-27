# Istio Usecases

Sammlung praktischer Istio-Beispiele, jeweils als eigenständiges Verzeichnis mit
Manifesten, Install-/Test-Skripten und eigener `readme.md`.

Jeder Usecase steht für ein wiederkehrendes Betriebsproblem, das sich lösen lässt,
indem man es ins Mesh verlagert statt in jede einzelne Anwendung.

- [Traffic-Management](#traffic-management): Rate Limits, Routing, Fault Injection,
  Timeouts, Retries und Circuit Breaking,
  Mirroring, `X-Forwarded-For`, Wartungsmodus
- [Sicherheit](#sicherheit): AuthorizationPolicy, Egress Lockdown, TLS Origination
- [Lokale Entwicklung](#lokale-entwicklung): mirrord, Telepresence, ktunnel, DevSpace
- [OpenShift und Multi-Cluster](#openshift-und-multi-cluster): Open-Source-Istio auf
  OpenShift/OVN, Egress Gateway, eigene CA, Anbindung an GKE
- [Werkzeuge](#werkzeuge): VirtualService-Analyse, Healthcheck, Namespace-Inspektion
- [Hintergrund](#hintergrund): gRPC, wann Istio nicht passt

## Traffic-Management

- [`ratelimits/`](ratelimits/readme.md): Istio Local Rate Limiting am Beispiel eines
  `nginx`-Deployments, abgesichert durch einen `EnvoyFilter` mit Token-Bucket-Limit,
  inklusive Lasttest-Pod zur Verifikation.
  **Usecase:** Schützt einen Service vor Überlast, ohne Rate-Limiting-Code in der
  Anwendung. Das Limit gilt pro Sidecar, das Gesamtlimit wächst also mit der
  Replica-Zahl.
- [`ratelimitService/`](ratelimitService/readme.md): Istio Global Rate Limiting: ein über
  alle nginx-Replicas gemeinsam geltendes Limit, durchgesetzt via externem
  Envoy-RateLimit-Service (Redis-Backend) statt per-Sidecar-Token-Bucket.
  **Usecase:** Löst genau die Schwäche von `ratelimits`: ein lokales Limit pro
  Sidecar reicht nicht, um z. B. ein vertraglich zugesichertes Kontingent pro Kunde
  durchzusetzen, wenn die Replica-Zahl per Autoscaling schwankt. Der zentrale
  Rate-Limit-Service macht das Limit unabhängig von der Instanzzahl.
- [`namespaceRouting/`](namespaceRouting/readme.md): Istio Traffic Routing anhand des
  Source Namespace: Clients aus zwei unterschiedlichen Namespaces (`extern`/`intern`)
  rufen denselben Service auf, werden per `VirtualService`/`DestinationRule` aber auf
  unterschiedliche Backend-Pods geroutet.
  **Usecase:** Erlaubt unter derselben URL unterschiedliche Funktionsumfänge für
  unterschiedliche Aufrufer (z. B. reduzierte API für externe Partner, volle API
  intern), ohne dass Clients das an der Adresse erkennen oder die Anwendung selbst
  Herkunfts-Logik einbaut.
- [`faultInjection/`](faultInjection/readme.md): Istio HTTP Fault Injection: ein
  `VirtualService` injiziert per `x-fault`-Header gezielt Delay (5s) oder Abort
  (HTTP 500) in Requests an ein `nginx`-Deployment, ohne den Service selbst zu ändern.
  **Usecase:** Prüft Timeout-, Retry- und Circuit-Breaker-Konfiguration von Clients
  gegen echtes Fehlverhalten, ohne Testcode im Zielservice und ohne dass ein
  "echter" Fehler erst in Produktion auftreten muss.
- [`resilience/`](resilience/readme.md): Timeouts, Retries und Circuit Breaking mit
  `VirtualService` und `DestinationRule`. Retries und Outlier Detection umgehen einen
  Pod, der immer HTTP 500 liefert, ein Timeout bricht langsame Antworten nach 1s ab, ein
  Connection-Pool-Limit weist Überlast sofort mit HTTP 503 ab. Ein fortio-Client misst
  das Ergebnis und liest die Envoy-Zähler aus.
  **Usecase:** Ist das Gegenstück zu `faultInjection`. Fehlerbehandlung, die sonst jede
  Anwendung mit eigener Bibliothek nachbaut, liegt einheitlich im Sidecar des Aufrufers.
  Der Use-Case zeigt auch zwei Fallen. Istio wiederholt 503 schon ohne eigene Regel, und
  Retries über mehrere Hops vervielfachen die Last.
- [`mirrorLogging/`](mirrorLogging/readme.md): Istio Traffic Mirroring: ein
  `VirtualService` spiegelt jeden Request an `nginx` zusätzlich (fire-and-forget)
  an einen `logger`-Pod, der Methode, Header und Body protokolliert und dabei den
  `Authorization`-Wert (OAuth-Token) durch `*` ersetzt — der Client bekommt nur die
  Antwort von `nginx` zu sehen.
  **Usecase:** Ermöglicht, eine neue Service-Version mit echtem Produktionstraffic
  zu beobachten oder Requests zu auditieren, ohne Nutzer zu gefährden.
- [`xForwardedFor/`](xForwardedFor/readme.md): Konfiguration von `X-Forwarded-For`
  am Istio Ingress-Gateway: ein per Gateway-Injection erzeugtes, eigenständiges
  Gateway wird über die Pod-Annotation `proxy.istio.io/config`
  (`gatewayTopology.numTrustedProxies`) so eingestellt, dass es einer definierten
  Anzahl vorgeschalteter Proxy-Hops beim Auswerten von `X-Forwarded-For` vertraut.
  **Usecase:** Ohne korrekt gesetztes `numTrustedProxies` verwirft das Gateway
  entweder die echte Client-IP hinter einem vorgeschalteten Loadbalancer/CDN
  oder übernimmt eine vom Client frei fälschbare IP aus `X-Forwarded-For` —
  beides wirkt sich unmittelbar auf IP-basierte `AuthorizationPolicy`s, Logging
  und Geo-Routing aus. Der Wert muss exakt zur tatsächlichen Hop-Anzahl passen,
  da sowohl ein zu niedriger als auch ein zu hoher Wert kommentarlos auf die
  direkte Peer-Adresse zurückfällt.
- [`wartung/`](wartung/readme.md): Wartungsmodus nur mit Istio-Mitteln: Ein
  `kubectl apply -f manifestwartung/` lässt Aufrufe an einen Service mit
  `503 Service Unavailable` und `Retry-After: 300` beantworten, im Mesh wie am
  Ingress-Gateway. Varianten mit ArgoCD und einem CronJob für geplante Wartungsfenster
  liegen daneben.
  **Usecase:** Nimmt einen Service geordnet vom Netz, ohne Helm-Chart, Deployment oder
  Pod anzufassen. Clients bekommen eine eindeutige Antwort mit Wiederholzeitpunkt statt
  Timeouts oder Verbindungsfehlern.
- [`holdConnection/`](holdConnection/readme.md): Bisher nur ein Plan, Manifeste und Skripte fehlen noch.
  Geplant ist eine Sync-to-Async-Bridge hinter dem Ingress-Gateway: Ein synchroner Client wartet auf
  einer offen gehaltenen Verbindung, während die Verarbeitung im Cluster asynchron mit
  Callback läuft.
  **Usecase:** Zeigt, welche Timeouts und Retries entlang der Kette nötig sind und wie
  Consistent Hashing den Callback auf den Pod routet, der die Client-Verbindung hält.

## Sicherheit

- [`authorizationPolicy/`](authorizationPolicy/readme.md): Istio AuthorizationPolicy
  Allow/Deny anhand der Source-Workload-Identity: zwei Clients (`client-a`,
  `client-b`) mit jeweils eigenem `ServiceAccount` rufen denselben `backend`-Service
  auf. Per `kubectl apply -f incident.yaml` lässt sich ein Sicherheitsvorfall
  simulieren, der gezielt genau `client-b` (anhand Namespace + ServiceAccount)
  aussperrt, während `client-a` weiterhin zugelassen bleibt.
  **Usecase:** Zeigt, wie sich im Ernstfall (kompromittierter Client) der Zugriff
  eines einzelnen Workloads gezielt sperren lässt, per Deklaration ohne
  Codeänderung oder Redeploy des Backends. Die Identität basiert auf
  mTLS-Zertifikaten (SPIFFE-Identity) statt IP.
- [`egressLockdown/`](egressLockdown/readme.md): Istio Egress Lockdown: eine
  `Sidecar`-Ressource setzt für einen ganzen Namespace
  `outboundTrafficPolicy.mode: REGISTRY_ONLY`, sodass Workloads darin nur noch
  im Cluster bekannte Ziele (Kubernetes-Services) sowie einen per
  `ServiceEntry` gezielt freigegebenen externen Host erreichen (Default:
  interner Forgejo-Server `git.gmk.lan:3300`, per Parameter an `install.sh`
  und `run.sh` änderbar). Jeden anderen Cluster-externen Host blockiert der
  Sidecar.
  **Usecase:** Sperrt einen Namespace vollständig gegen Zugriffe außerhalb
  des Clusters — etwa für sensible Workloads, die aus Compliance- oder
  Datenschutzgründen keinerlei ausgehenden Internetzugriff haben dürfen,
  aber dennoch z. B. auf den internen Git-Server zugreifen müssen — ohne
  NetworkPolicies pro Pod pflegen zu müssen und ohne dass die Anwendung
  selbst etwas davon merkt. Interne Cluster-Kommunikation bleibt
  unangetastet.
- [`externalServiceTls/`](externalServiceTls/readme.md): Istio TLS Origination für
  Egress-Traffic: `ServiceEntry`, `DestinationRule` (`tls.mode: SIMPLE`) und
  `VirtualService` sorgen dafür, dass der Envoy-Sidecar die TLS-Verbindung zu einem
  externen Dienst (`api.github.com`) selbst aufbaut, während der App-Container nur
  Klartext-HTTP spricht.
  **Usecase:** TLS-Handling (Zertifikate, CA-Bundles, Cipher-Version) wandert aus
  dem Anwendungscode ins Mesh. Das gepinnte CA-Zertifikat ist besonders in
  Offline-/Air-Gap-Umgebungen relevant, die zur Laufzeit kein öffentliches
  CA-Bundle nachladen können.

## Lokale Entwicklung

Alle vier Anleitungen nutzen denselben Aufbau. Ein `nginx`-Deployment läuft im Mesh, der
lokale Stand soll die Requests an den Service `nginx` beantworten. Bei mirrord, Telepresence
und ktunnel antwortet ein lokaler `nginx`-Container, bei DevSpace der Cluster-Pod mit den
synchronisierten Dateien.

- [`devtools/mirrord/`](devtools/mirrord/mirrord.md): mirrord hängt einen lokalen Container an einen
  Cluster-Pod und leitet dessen eingehenden Traffic um (`steal`) oder kopiert ihn
  (`mirror`). Die Anleitung nutzt nur das Open-Source-CLI, ohne Operator.
  **Usecase:** Entwickler debuggen lokal mit echtem Cluster-Traffic, Cluster-DNS und den
  Umgebungsvariablen des Pods, ohne etwas dauerhaft im Cluster zu installieren.
- [`devtools/telepresence/`](devtools/telepresence/telepresence.md): Telepresence leitet den Traffic
  eines Workloads per `intercept` oder `replace` auf einen lokalen Container um oder
  kopiert ihn per `wiretap`. Anders als mirrord braucht es dafür den dauerhaft im
  Cluster installierten traffic-manager.
  **Usecase:** Entwickler arbeiten lokal mit echtem Cluster-Traffic. Das passt, wenn eine
  dauerhaft installierte Komponente im Cluster erlaubt ist.
- [`devtools/ktunnel/`](devtools/ktunnel/ktunnel.md): ktunnel baut einen Reverse-Tunnel vom Cluster zum
  Laptop und stellt ihn als zusätzlichen Service bereit. Welche Requests dort landen,
  entscheidet ein `VirtualService`, der Cluster-Pod bleibt unverändert.
  **Usecase:** Ein lokaler Container bekommt gezielt ausgewählte Requests aus dem Mesh.
  ktunnel fängt dafür keinen Traffic ab und braucht keinen Agent im Ziel-Pod.
- [`devtools/devspace/`](devtools/devspace/devspace.md): DevSpace leitet keinen Traffic zum
  Laptop um. Es synchronisiert lokale Dateien in einen Cluster-Pod und hält Port-Forward und
  Log-Stream offen. Mit `patches` ersetzt `devspace dev` den Pod durch eine angepasste Kopie.
  **Usecase:** Die Anwendung bleibt ein gewöhnlicher Pod im Mesh und lädt den lokalen Stand per
  Hot Reload oder Build im Container. Das passt für interpretierte Sprachen, Hot-Reload-Server
  und statische Dateien.

## OpenShift und Multi-Cluster

- [`helmChanges/`](helmChanges/readme.md): Istio zieht Charts und Images von Google Cloud nach
  `blob.istio.io`, `ghcr.io` und `docker.io/istio` um. Die Seite zeigt für die Versionen 1.26
  bis 1.32 Repo, Registry und Default-Hub und enthält die Befehle zum Umstellen.
  **Usecase:** Ab dem 16.12.2026 sind die alten Quellen abgeschaltet. Die Seite zeigt, welche
  Versionen und Einstellungen dann nicht mehr installieren oder keine Images mehr ziehen.
- [`ovintegration/`](ovintegration/readme.md): Open-Source-Istio (Upstream-Helm-Charts,
  nicht OpenShift Service Mesh) auf OpenShift mit OVN-Kubernetes: SCC-Rechte,
  `istio-cni` statt privilegierter Init-Container und ein Ingress-Gateway hinter einer
  OpenShift-Route.
  **Usecase:** Upstream-Istio läuft auf OpenShift, ohne dass App-Pods privilegierte
  Rechte brauchen. Die Anleitung erklärt auch, warum `profile=openshift` mit rohen
  Helm-Charts nicht funktioniert.
- [`ovintegration/egress-gateway/`](ovintegration/egress-gateway/egress-gateway.md):
  Egress Gateway auf OpenShift, erzwungen mit `EgressFirewall` und einer festen
  `EgressIP` von OVN-Kubernetes.
  **Usecase:** Ausgehender Traffic läuft über einen Kontroll- und Logpunkt und verlässt
  den Cluster mit einer einzigen Quell-IP, die die Perimeter-Firewall freischalten kann.
- [`ovintegration/custom-ca-tls.md`](ovintegration/custom-ca-tls.md): TLS-Terminierung
  am Ingress-Gateway mit einem Zertifikat der eigenen Sub-CA, der OpenShift-Router
  macht nur Passthrough.
  **Usecase:** Das Zertifikat liegt als normales Secret im Cluster und lässt sich per
  Secret-Update rotieren. SNI-Routing und Client-Zertifikate laufen im Mesh statt am Router.
- [`ovintegration/wildcard-ingress.md`](ovintegration/wildcard-ingress.md): Wildcard-Route,
  die den gesamten externen Traffic über den Istio Ingress Gateway führt.
  **Usecase:** Der Ingress Gateway wird zum einzigen externen Eingang des Clusters statt
  nur für eine Demo-Route.
- [`ovintegration/readme-googlecloud.md`](ovintegration/readme-googlecloud.md): dieselbe
  Basis-Installation auf GKE und was `platform=gke` in den Helm-Charts bewirkt.
  **Usecase:** Liefert den zweiten Cluster für die Multi-Cluster-Szenarien unten.
- [`ovintegration/istio-multi-cloud.md`](ovintegration/istio-multi-cloud.md):
  Architekturentscheidungen für die Verbindung eines OpenShift- mit einem GKE-Cluster:
  Netzwerk, Trust-Domain, Topologie (Multi-Primary, Primary-Remote, Federation).
  **Usecase:** Ausgewählte Dienste sind clusterübergreifend erreichbar, alle anderen
  bleiben isoliert.
- [`ovintegration/federation.md`](ovintegration/federation.md): setzt die Verbindung als Mesh
  Federation um, mit eigener Sub-CA je Cluster.
  **Usecase:** Beide Meshes behalten ihre eigene Kontrollebene. Für die Gegenseite sind
  nur explizit exportierte Services sichtbar.
- [`ovintegration/primary.md`](ovintegration/primary.md): setzt dieselbe Kombination als
  Multi-Primary auf getrennten Netzwerken um.
  **Usecase:** Beide Cluster bilden ein gemeinsames Mesh und führen gleichnamige Services
  automatisch zusammen. `discoverySelectors` schränken das auf freigegebene Namespaces ein.
- [`eastwestGateway/`](eastwestGateway/readme.md): Abschätzung nach BSI IT-Grundschutz, was
  nötig ist, wenn ein Cluster die Kube-API des anderen erreichen muss, und welche Rolle das
  East-West-Gateway dabei spielt.
  **Usecase:** Liefert die Maßnahmen und Prüfbefehle für die Freigabe einer Clusterkopplung
  per Multi-Primary oder Primary-Remote.

## Werkzeuge

- [`vs/`](vs/readme.md): `virtualservice.py` findet in einem Namespace
  `VirtualService`s und `DestinationRule`s, die sich überlagern, widersprechen oder auf
  nicht vorhandene Services, Ports, Gateways oder Subsets verweisen. Das Tool prüft den
  Cluster oder mit `--file` YAML-Dateien, den Offline-Test führt die CI aus.
  **Usecase:** Findet Konfigurationen, die Istio ohne Fehler annimmt, dann aber nur zum
  Teil anwendet oder mit HTTP 503 beantwortet.
- [Healthcheck](#healthcheck): `istio-healthcheck.py` prüft eine Istio-Installation
  clusterweit.
- [Namespace-Inspektion](#namespace-inspektion): `istio-inspect.py` zeigt, was in einem
  Namespace über Istio erreichbar ist.

### Healthcheck

[`istio-healthcheck.py`](istio-healthcheck.py) prüft eine Istio-Installation
clusterweit. Es braucht nur Python ab 3.11 und `oc` oder `kubectl`. `istioctl` und
pip-Pakete sind nicht nötig, das Skript läuft also auch unter Windows mit `oc.exe`.
Die gemeinsamen Hilfsfunktionen liegen in [`istiocli.py`](istiocli.py), die Datei muss
neben dem Skript liegen.

Das Skript prüft:

- istiod-Deployments je Revision mit Version, Replicas und Restarts
- die neun Kern-CRDs von Istio
- Sidecar-Injector- und Validierungs-Webhooks, deren `caBundle` und Ziel-Service
- Gateway-Deployments, die externe Adresse von LoadBalancer-Services und ob zu
  jeder `Gateway`-Ressource ein passender Pod läuft
- die DaemonSets `istio-cni` und `ztunnel`. Fehlt `istio-cni` auf OpenShift,
  gibt es eine Warnung.
- die Laufzeit der Mesh-Root-CA, der Signing-CA aus `cacerts` oder
  `istio-ca-secret` und aller `credentialName`-Secrets der Gateways. Aus
  Secrets liest das Skript nur die Zertifikats-Keys, nie den privaten Schlüssel.
- STALE-Proxys, Proxys mit anderer Version als istiod und Sidecars, die nicht
  mit istiod verbunden sind
- Pods ohne Sidecar in Namespaces mit Injection, `istio.io/rev`-Labels ohne
  passende Revision, Deployments mit `ReplicaFailure` wie einer fehlenden
  `anyuid`-SCC auf OpenShift, dazu nicht bereite oder oft neu gestartete
  `istio-proxy`-Container

Exit-Code: `0` = OK, `1` = Warnungen, `2` = Fehler.

```bash
# Windows, oc.exe im PATH
python istio-healthcheck.py

# kubectl statt oc, anderer Context
python3 istio-healthcheck.py --cli kubectl --context my-cluster

# nur Probleme ausgeben, Zertifikatswarnung ab 60 Tagen
python3 istio-healthcheck.py --problems-only --cert-warn-days 60

# ohne clusterweite Leserechte: Pods/Deployments/Services/Gateways nur in diesen Namespaces
python3 istio-healthcheck.py -n istio-ingress -n my-app

# ohne pods/exec-Recht in istio-system
python3 istio-healthcheck.py --no-sync
```

Diese Befehle führt das Skript intern aus, `<cli>` steht für `oc` oder `kubectl`:

```bash
<cli> get namespace istio-system -o json
<cli> get namespaces -o json
<cli> get customresourcedefinitions -o name
<cli> get mutatingwebhookconfigurations -o json
<cli> get validatingwebhookconfigurations -o json
<cli> get daemonsets -A -o json
<cli> get deployments -A -o json            # mit -n: je Namespace
<cli> get pods -A -o json
<cli> get services -A -o json
<cli> get gateways.networking.istio.io -A -o json
<cli> get configmap istio-ca-root-cert -n istio-system --ignore-not-found -o 'jsonpath={.data.root-cert\.pem}'
<cli> get secret cacerts -n istio-system --ignore-not-found -o 'jsonpath={.data.ca-cert\.pem}'
<cli> get secret istio-ca-secret -n istio-system --ignore-not-found -o 'jsonpath={.data.ca-cert\.pem}'
<cli> get secret <credentialName> -n <gateway-pod-ns> --ignore-not-found \
      -o 'jsonpath={.data.tls\.crt}{"|"}{.data.cert}{"|"}{.data.ca\.crt}{"|"}{.data.cacert}'
<cli> get pods -n istio-system -l app=istiod -o json
<cli> exec -n istio-system <istiod-pod> -- pilot-discovery request GET /debug/syncz
```

### Namespace-Inspektion

[`istio-inspect.py`](istio-inspect.py) zeigt für einen Namespace, was über Istio
erreichbar ist: Pods mit Sidecar-Status, Services, Gateways, VirtualServices,
DestinationRules, ServiceEntries, PeerAuthentication, AuthorizationPolicies und auf
OpenShift auch Routes. Am Ende fasst es zusammen, welche Hosts nach außen offen
sind. Wie der Healthcheck braucht es nur Python ab 3.11, `oc` oder `kubectl` und
[`istiocli.py`](istiocli.py) im selben Verzeichnis.

Den Sync-Status der Proxys holt das Skript auf einem von zwei Wegen:

- Mit `istioctl` im PATH ruft es `istioctl proxy-status` auf und am Ende
  `istioctl analyze` für den Namespace.
- Ohne `istioctl` oder mit `--no-istioctl` liest es `/debug/syncz` per `exec`
  aus jedem istiod-Pod. Dafür braucht es das Recht `pods/exec` im
  Istio-Namespace. `istioctl analyze` fällt in diesem Fall weg.

Antwortet ein istiod-Pod nicht, zeigt das Skript den Fehler über der Tabelle an.
Die Proxys, die mit diesem Pod verbunden sind, fehlen dann in der Liste.

```bash
# istioctl verwenden, falls vorhanden
python3 istio-inspect.py my-app

# anderer Context, ohne istioctl analyze
python3 istio-inspect.py my-app --context my-cluster --no-analyze

# ohne istioctl, istiod in einem anderen Namespace
python3 istio-inspect.py my-app --no-istioctl --istio-namespace istio-system-canary

# kubectl statt oc
python3 istio-inspect.py my-app --cli kubectl
```

Diese Befehle führt das Skript intern aus, `<cli>` steht für `oc` oder `kubectl`:

```bash
<cli> get <ressource> -n my-app -o json     # pods, services, gateways, virtualservices,
                                            # destinationrules, serviceentries,
                                            # peerauthentications, authorizationpolicies, routes
# mit istioctl
istioctl proxy-status --istioNamespace istio-system
istioctl analyze -n my-app
# ohne istioctl
<cli> get pods -n istio-system -l app=istiod -o json
<cli> exec -n istio-system <istiod-pod> -- pilot-discovery request GET /debug/syncz
```

## Hintergrund

- [`grpc/grpc.md`](grpc/grpc.md): gRPC im Sidecar-Modus: welche L7-Funktionen greifen,
  warum Load-Balancing pro Call erst mit dem Mesh funktioniert, und was Proxyless gRPC
  kann.
- [`not-istio.md`](not-istio.md): Die Gegenfrage zu diesem Repo: wann sich ein Service
  Mesh nicht lohnt und welche Alternativen es gibt.

## Tests

Für die Funktionen von Healthcheck und `istiocli.py`, die ohne Cluster auskommen,
liegen pytest-Tests unter [`tests/`](tests/). Die Test-Zertifikate in `tests/fixtures/` haben feste
Ablaufdaten (UTCTime 2030, GeneralizedTime 2055). Die Tests brauchen keinen Cluster.

```bash
uv run pytest
```

## Voraussetzungen

- laufender Kubernetes-Cluster mit installiertem Istio
- `kubectl` mit gültigem Kontext auf diesen Cluster
  - Falls stattdessen nur `~/oc` (OpenShift-CLI) verfügbar ist:
    `source alias.sh` setzt `kubectl` als Alias auf `~/oc`
