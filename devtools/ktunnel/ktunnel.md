# ktunnel mit Istio: lokalen Container aus dem Cluster erreichbar machen

[ktunnel](https://github.com/omrikiei/ktunnel) baut einen Reverse-Tunnel vom Cluster zum
eigenen Rechner. Im Cluster läuft ein ktunnel-Server, der Ports öffnet und jede Verbindung
über einen gRPC-Stream an die lokale CLI weiterreicht. Die CLI verbindet sie dann mit einem
Port auf `localhost`.

Der Aufbau ist derselbe wie in [mirrord/mirrord.md](../mirrord/mirrord.md) und
[telepresence/telepresence.md](../telepresence/telepresence.md): Ein `nginx`-Deployment läuft im
Istio-Mesh (Namespace `ktunneltest`), ein lokaler `nginx`-Container soll Requests an den
Service `nginx` beantworten. Anders als die beiden anderen Werkzeuge fängt ktunnel aber keinen
Traffic ab. Es stellt nur einen zusätzlichen Service bereit, hinter dem der Laptop steht. Welche
Requests dort landen, entscheidet eine Istio-VirtualService. Der Cluster-Pod bleibt dabei
unverändert.

Getestet habe ich mit ktunnel 2.5.0, kind (Kubernetes 1.37) und Istio 1.32.0 (Sidecar-Modus).

## Architektur

```
curl-Pod (Mesh) ──mTLS──> Service nginx
                            │  VirtualService "nginx" (Entscheidung im istio-proxy des Aufrufers)
                            ├─ ohne Header ───────────> nginx-Pod (unverändert)
                            └─ x-ktunnel: <user> ─────> Service ktunnel-nginx
                                                          │
                                                  ktunnel-nginx-Pod
                                                    ├─ istio-proxy (terminiert mTLS)
                                                    └─ ktunnel server
                                                         ├─ Port 80 (öffnet erst, wenn die CLI verbunden ist)
                                                         └─ Steuerport 28688 (gRPC)
                                                                ▲
                                                                │ Port-Forward über die Kube-API
                                                         ktunnel CLI (lokal)
                                                                │
                                                                ▼
                                                         nginx-local (Docker, 127.0.0.1:18080)
```

- `ktunnel expose <name> <port>:<lokaler Port>` legt im Cluster ein Deployment, einen Service
  und ein Secret `<name>` an. Das Secret enthält ein Zertifikat und ein Token, beide pro Lauf
  neu erzeugt. Der Server-Pod bekommt im Mesh-Namespace einen `istio-proxy` wie jeder andere Pod.
- Die CLI baut einen Port-Forward auf den Steuerport 28688 auf. Darüber läuft ein TLS-gesicherter
  gRPC-Stream, der Server verlangt das Token. Erst danach öffnet der Server Port 80 im Pod.
- Ein Request an `ktunnel-nginx` geht durch den `istio-proxy` des Server-Pods (mTLS endet dort),
  dann als Klartext an den Server, durch den Stream zur CLI und weiter an `localhost:18080`.
- `Ctrl+C` löscht Deployment, Service und Secret wieder.
- Mit `ktunnel inject deployment` gibt es die umgekehrte Nutzung: Der Server läuft als
  zusätzlicher Container im App-Pod, und die App erreicht über `localhost:<port>` einen Dienst auf
  dem Laptop (Abschnitt 7).

## Was braucht man?

| Was | Wo | Anmerkung |
|---|---|---|
| `ktunnel` CLI 2.x | lokal | Binary von den [GitHub-Releases](https://github.com/omrikiei/ktunnel/releases). **Nicht** `go install`, siehe Fund 1 |
| ein lokaler Dienst | lokal | beliebiges Programm oder beliebiger Container, der auf `localhost` lauscht. Docker braucht ktunnel selbst nicht, Image und libc sind egal |
| Image `docker.io/omrieival/ktunnel:<version>` | Cluster-Nodes | Server-Image, Tag folgt der CLI-Version. Spiegel ohne Pull-Limit: `ghcr.io/omrikiei/ktunnel` |
| RBAC für Entwickler | Cluster | [rbac/ktunnel-cli.yaml](rbac/ktunnel-cli.yaml) für `expose`/`inject`, [rbac/ktunnel-client.yaml](rbac/ktunnel-client.yaml) für die Manifest-Variante |
| VirtualService | Ziel-Namespace | leitet Requests an `nginx` auf `ktunnel-nginx` um, siehe Abschnitt 4 |

Im Cluster wird nichts dauerhaft installiert, also keine CRDs, kein Operator und kein Webhook.
Der Server-Pod braucht keine Capabilities, kein `hostPID` und keine hostPath-Volumes. ktunnel
setzt nur bei Ports unter 1024 den Pod-Sysctl `net.ipv4.ip_unprivileged_port_start=0`, den
Kubernetes als sicher einstuft.

## Vergleich mit mirrord und Telepresence (jeweils OSS)

| | mirrord | Telepresence | ktunnel |
|---|---|---|---|
| Dauerhaft im Cluster | nichts | traffic-manager, ClusterRole, Webhook | nichts. In der Manifest-Variante ein Server-Deployment |
| Wie Traffic zum Laptop kommt | Agent biegt Port im Ziel-Pod per iptables um | traffic-agent biegt per nftables um | gar nicht von selbst. Ein VirtualService routet auf den Tunnel-Service |
| Ziel-Pod | unverändert | Sidecar-Modus: Neustart mit Agent | `expose`: unverändert. `inject`: Neustart mit Sidecar, beim Beenden noch einmal |
| Privilegierte Pods | Agent mit `SYS_ADMIN`, `NET_ADMIN`, `hostPID` | Init-Container mit `NET_ADMIN` | keine |
| Header-Filter | im Agent | im traffic-agent | im VirtualService. Wirkt nur für Aufrufer mit Sidecar |
| Mirror | ja | `wiretap` | nein |
| Env, DNS, Volumes, ausgehender Traffic des lokalen Prozesses aus dem Pod | ja | ja | nein. Der lokale Prozess bleibt lokal |
| Lokales Image | nur glibc | beliebig | beliebig |
| Rechte des Entwicklers | Job, Pod-Log, Port-Forward | Port-Forward auf `traffic-manager-0` | `expose`: Deployment, Service und Secret anlegen. Manifest-Variante: nur lesen und Port-Forward |
| Mehrere Entwickler auf einem Ziel | keine Sperre ohne Operator | traffic-manager erkennt Konflikte | ein Server pro Entwickler, verschiedene Header-Werte im VirtualService |

ktunnel braucht von den drei Werkzeugen die wenigsten Rechte im Cluster und keine privilegierten Pods.
Die Arbeit, die mirrord und Telepresence im Pod erledigen, übernimmt hier Istio. Was der
Pod-Kontext liefern würde (Env, Secrets, DNS, ausgehende Verbindungen), muss der lokale Prozess
selbst mitbringen.

## Funde

### 1. `go install` liefert die Version von 2023

`go install github.com/omrikiei/ktunnel@latest` installiert 1.6.1 vom September 2023. Die
Releases ab 2.0.1 liegen nicht unter einem Go-Modulpfad `/v2`, deshalb findet `@latest` sie
nicht. Mit 1.6.1 habe ich im selben Aufbau Folgendes gesehen:

| Verhalten mit 1.6.1 | Stand 2.5.0 |
|---|---|
| Die CLI verband sich 40 bis 50 ms bevor der Server lauschte (`connection refused` auf 28688). Es gibt keine Readiness-Probe und keinen Reconnect, die CLI hing danach ohne Funktion. Das passierte bei jedem Start mit neuem Server-Pod | Reconnect mit Backoff, der erste Versuch klappte |
| `expose nginx ... -r` patchte das bestehende `nginx`-Deployment per Merge-Patch: nur noch der ktunnel-Container, Service auf `tcp-80`/`targetPort 80`. Nach `Ctrl+C` blieb das so, und jeder Aufruf von `nginx` scheiterte | `-r` nutzt ein vorhandenes Deployment unverändert und räumt nur auf, was es selbst angelegt hat |
| Steuerport ohne Authentifizierung | Token und TLS pro Lauf. Ausnahmen in Fund 3 |

`kubectl apply -f manifests/` reichte nach dem kaputten 1.6.1-Lauf nicht: Es holte den
nginx-Container zurück, ließ aber den ktunnel-Container im Deployment (Pod `3/3`). Erst
`kubectl replace -f manifests/10-nginx-deployment.yaml` stellte das Original wieder her.

### 2. ktunnel ersetzt kein bestehendes Deployment

Mit 2.5.0 meldet `expose nginx 80:18080 -r` gegen das App-Deployment:

```
--reuse is tunnelling through deployment ktunneltest/nginx as it stands, so this run is UNENCRYPTED and UNAUTHENTICATED
use the existing deployment ktunneltest/nginx as it is (1 replica(s), image nginxinc/nginx-unprivileged:1.30-trixie); it will be neither modified nor deleted
service ktunneltest/nginx does not route to port 80, so nothing in the cluster will reach the tunnel there
```

Danach versucht die CLI endlos, sich mit Port 28688 im nginx-Pod zu verbinden, wo kein Server
läuft. Die App antwortet weiter normal. Zum Ersetzen muss man also umrouten. Mit Istio geht das
per VirtualService (Abschnitt 4). Ohne Mesh müsste man den Selector des Services umbiegen.

### 3. Ohne Token übernimmt ein beliebiger Pod den Tunnel

Der Server lauscht auf `0.0.0.0:28688`. Ein Token prüft er nur, wenn die CLI ihn selbst angelegt
hat. In drei Fällen fehlt diese Prüfung:

- `--reuse` gegen ein Deployment, das ktunnel nicht angelegt hat, also auch die Manifest-Variante
  in Abschnitt 6
- `ktunnel server` aus einem eigenen Manifest mit `ktunnel client`, denn der Client hat keine
  Option für ein Token
- `--insecure`

Im Test lief der Server aus [server/20-ktunnel-server.yaml](server/20-ktunnel-server.yaml) ohne
verbundene CLI. Ein Pod ohne Sidecar hängte sich mit `ktunnel client -H <Pod-IP>
8080:nginx.ktunneltest.svc:80` als Client an. Danach gingen alle Requests mit
`x-ktunnel: <user>` an diesen Pod statt an den Laptop. Ein Angreifer sieht so Header, Cookies und
Bodies, die für den Entwickler gedacht waren.

Den Port sperrt [istio/authz-deny-control-port.yaml](istio/authz-deny-control-port.yaml), eine
`DENY`-Policy auf Port 28688:

| Aufrufer | ohne Policy | mit Policy |
|---|---|---|
| curl-Pod (Mesh) auf `<Pod-IP>:28688` | `415` vom gRPC-Server | `403` |
| fremder ktunnel-Client ohne Sidecar | Tunnel steht, bekommt den Traffic | `PermissionDenied desc = RBAC: access denied` |
| Port-Forward des Entwicklers | geht | geht |

Der Port-Forward verbindet sich im Netzwerk-Namespace des Pods mit `localhost:28688` und läuft
damit nicht durch den `istio-proxy`. Die Policy trifft ihn deshalb nicht. Auch ein Pod ohne
Sidecar wird gesperrt, weil der `istio-proxy` des Server-Pods im Modus `PERMISSIVE` jede
eingehende Verbindung annimmt und prüft.

Die Policy schadet auch bei `expose` nicht, wo das Token schon schützt. Sie wählt per Label
`app.kubernetes.io/name: ktunnel-nginx` beide Varianten aus.

### 4. Nach einem Neustart der CLI scheitert der erste Request

Wird die CLI beendet und neu gestartet, während der Server-Pod weiterläuft (Manifest-Variante,
Reconnect nach Standby), endet der erste Request mit `503`:

```
upstream connect error or disconnect/reset before headers. reset reason: connection termination
```

Der `istio-proxy` des Server-Pods hält eine Keepalive-Verbindung zum alten Tunnel-Listener und
schickt den nächsten Request darüber. In drei Neustarts war jeweils der erste Request `503`, die
folgenden `200`. Mit [istio/sidecar-no-inbound-keepalive.yaml](istio/sidecar-no-inbound-keepalive.yaml)
(`inboundConnectionPool.http.maxRequestsPerConnection: 1`) waren alle Requests `200`. Die
Ressource wirkt nur auf den Server-Pod, die App ist nicht betroffen. Das Problem gleicht Fund 2
in [telepresence.md](../telepresence/telepresence.md).

### 5. `inject` öffnet den Laptop für den ganzen Cluster

Der Sidecar von `ktunnel inject` lauscht auf allen Interfaces des Pods. Die App erreicht den
getunnelten Port über `localhost:9000`, jeder andere Pod im Cluster über `<Pod-IP>:9000`. Im Test
kam vom curl-Pod aus `curl http://<nginx-Pod-IP>:9000` die Seite des lokalen Containers zurück. Außerdem steht das Token bei `inject` im Klartext in der Pod-Spec
(`KTUNNEL_TOKEN` als `value`), lesbar für jeden mit `get pods` oder `get deployments`, und der
Stream ist nicht verschlüsselt.

[istio/authz-deny-inject-ports.yaml](istio/authz-deny-inject-ports.yaml) sperrt 28688 und 9000 am
App-Pod. Danach gab `<Pod-IP>:9000` `403` zurück, `localhost:9000` aus dem nginx-Container lief
weiter.

### 6. Ein Server pro Entwickler

Ein zweiter Client am selben Server bekommt vom Server:

```
tunnel server: failed opening listener type TCP on port 8080: listen tcp :8080: bind: address already in use
```

Der erste Tunnel läuft weiter. Der zweite Client versucht es aber alle paar Sekunden erneut und
übernimmt den Port, sobald der erste sich trennt. Für mehrere Entwickler braucht es also einen
Server je Entwickler (`ktunnel expose ktunnel-<user> ...`) und je einen Header-Wert im
VirtualService.

## Dateien

| Datei | Inhalt |
|---|---|
| [manifests/00-namespace.yaml](manifests/00-namespace.yaml) | Namespace `ktunneltest` mit `istio-injection: enabled` |
| [manifests/05-nginx-html.yaml](manifests/05-nginx-html.yaml) | ConfigMap mit `index.html` "Antwort aus dem CLUSTER" |
| [manifests/10-nginx-deployment.yaml](manifests/10-nginx-deployment.yaml) | `nginxinc/nginx-unprivileged:1.30-trixie`, 1 Replica, Port 8080, ohne root |
| [manifests/11-nginx-service.yaml](manifests/11-nginx-service.yaml) | Service `nginx` Port 80 auf `targetPort` 8080 |
| [test/curl-pod.yaml](test/curl-pod.yaml) | Test-Client im Mesh |
| [local/index.html](local/index.html) | Seite des lokalen Containers: "Antwort vom LOKALEN nginx-Container" |
| [istio/vs-header-routing.yaml](istio/vs-header-routing.yaml) | VirtualService: Header `x-ktunnel: ${KTUNNEL_USER}` → `ktunnel-nginx`, Rest → `nginx` |
| [istio/vs-all-traffic.yaml](istio/vs-all-traffic.yaml) | VirtualService: alles → `ktunnel-nginx` |
| [istio/authz-deny-control-port.yaml](istio/authz-deny-control-port.yaml) | sperrt Port 28688 am Server-Pod (Fund 3) |
| [istio/authz-deny-inject-ports.yaml](istio/authz-deny-inject-ports.yaml) | sperrt 28688 und 9000 am App-Pod bei `inject` (Fund 5) |
| [istio/sidecar-no-inbound-keepalive.yaml](istio/sidecar-no-inbound-keepalive.yaml) | keine Keepalive-Verbindungen zum Tunnel (Fund 4) |
| [server/20-ktunnel-server.yaml](server/20-ktunnel-server.yaml) | fester ktunnel-Server mit Readiness-Probe und Security-Context (Abschnitt 6) |
| [rbac/ktunnel-cli.yaml](rbac/ktunnel-cli.yaml) | minimale Rechte für `expose` und `inject` + Test-ServiceAccount `ktunnel-cli` |
| [rbac/ktunnel-client.yaml](rbac/ktunnel-client.yaml) | minimale Rechte für die Manifest-Variante + Test-ServiceAccount `ktunnel-client` |

## Voraussetzungen

- Kubernetes-Cluster mit Istio (Sidecar-Injection)
- `kubectl` mit gültigem Kontext
- `ktunnel` CLI und Docker lokal (Docker nur für den Beispiel-Container)

ktunnel installieren:

```bash
VERSION=2.5.0
curl -fsSL -o /tmp/ktunnel.tar.gz \
  https://github.com/omrikiei/ktunnel/releases/download/v${VERSION}/ktunnel_${VERSION}_Linux_x86_64.tar.gz
tar -xzf /tmp/ktunnel.tar.gz -C ~/.local/bin ktunnel
ktunnel version
# 2.5.0
```

Laut Release-Notes gibt es auch `brew install omrikiei/ktunnel/ktunnel` und
`kubectl krew install tunnel`. Beides habe ich nicht ausprobiert.

## 1. Cluster-Seite deployen

```bash
cd devtools/ktunnel
kubectl apply -f manifests/
kubectl apply -f test/curl-pod.yaml
kubectl -n ktunneltest rollout status deploy/nginx --timeout=120s
kubectl -n ktunneltest wait --for=condition=Ready pod/curl --timeout=120s
kubectl -n ktunneltest get pods      # beide Pods 2/2 (App + istio-proxy)

kubectl -n ktunneltest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace ktunneltest)
```

## 2. Lokalen Container starten

ktunnel verbindet nur TCP auf `localhost`. Der Container wird deshalb ganz normal mit
Port-Mapping gestartet, hier auf `127.0.0.1:18080`:

```bash
docker run -d --rm --name nginx-local -p 127.0.0.1:18080:8080 \
  -v "$PWD/local/index.html:/usr/share/nginx/html/index.html:ro" \
  nginxinc/nginx-unprivileged:1.30-trixie
curl -s localhost:18080
# Antwort vom LOKALEN nginx-Container (via ktunnel)
```

## 3. Tunnel-Service anlegen (`expose`)

```bash
ktunnel expose -n ktunneltest ktunnel-nginx 80:18080
```

Die CLI sagt vorher, was sie anlegt und was sie beim Beenden wieder löscht:

```
In namespace ktunneltest, ktunnel will:
  create deployment ktunneltest/ktunnel-nginx (1 replica(s), image docker.io/omrieival/ktunnel:v2.5.0)
  create service ktunneltest/ktunnel-nginx (ClusterIP, port(s) 80->80)
On exit it will remove what it created: deployment ktunnel-nginx, service ktunnel-nginx.
...
starting tcp tunnel from source 80 to target localhost:18080
tunnel established
```

In einem zweiten Terminal:

```bash
kubectl -n ktunneltest get pods
# zusätzlich: ktunnel-nginx-<id>   2/2   Running   (Server + istio-proxy)
kubectl -n ktunneltest get secret
# ktunnel-nginx   Opaque   3      (Zertifikat, Schlüssel, Token)

kubectl -n ktunneltest exec curl -c curl -- curl -s http://ktunnel-nginx
# Antwort vom LOKALEN nginx-Container (via ktunnel)
kubectl -n ktunneltest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace ktunneltest)   <- noch keine Umleitung
```

`Ctrl+C` beendet den Tunnel und räumt auf:

```
Deleted deployment ktunnel-nginx
Deleted service ktunnel-nginx
Deleted secret ktunnel-nginx
```

Der Server-Container bekommt `allowPrivilegeEscalation: false` und `drop: ["ALL"]`, wegen Port 80
den Pod-Sysctl `net.ipv4.ip_unprivileged_port_start=0` und als Ressourcen 100m/100M Request und
500m/1G Limit. Kleinere Werte setzt man mit `--server-cpu-request`, `--server-cpu-limit`,
`--server-memory-request` und `--server-memory-limit`. Was `expose` anlegen würde, zeigt
`ktunnel expose -n ktunneltest ktunnel-nginx 80:18080 --print-manifests`, ohne den Cluster zu
kontaktieren.

## 4. Traffic per VirtualService umleiten

Damit Requests an `nginx` beim Laptop landen, kommt ein VirtualService dazu. Der Tunnel aus
Abschnitt 3 muss dafür laufen.

Nur Requests mit Header `x-ktunnel: <eigener $USER>`
([istio/vs-header-routing.yaml](istio/vs-header-routing.yaml)):

```bash
sed "s|\${KTUNNEL_USER}|$USER|" istio/vs-header-routing.yaml | kubectl apply -f -

kubectl -n ktunneltest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace ktunneltest)
kubectl -n ktunneltest exec curl -c curl -- curl -s -H "x-ktunnel: $USER" http://nginx
# Antwort vom LOKALEN nginx-Container (via ktunnel)
kubectl -n ktunneltest exec curl -c curl -- curl -s -H "x-ktunnel: jemand" http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace ktunneltest)
```

Gesamter Traffic ([istio/vs-all-traffic.yaml](istio/vs-all-traffic.yaml)):

```bash
kubectl apply -f istio/vs-all-traffic.yaml
kubectl -n ktunneltest exec curl -c curl -- curl -s http://nginx
# Antwort vom LOKALEN nginx-Container (via ktunnel)
```

Beide Dateien heißen `nginx`, die zweite ersetzt also die erste. Ohne laufenden Tunnel liefern
die umgeleiteten Requests `503`, weil der Server Port 80 erst mit verbundener CLI öffnet. Danach
die VirtualService wieder löschen oder auf die Header-Variante zurückstellen.

Die Routing-Entscheidung trifft der `istio-proxy` des Aufrufers. Ein Pod ohne Sidecar bekam im
Test auch mit `vs-all-traffic.yaml` die Antwort aus dem Cluster. Für Requests über das
Ingress-Gateway müsste der VirtualService zusätzlich am Gateway hängen (`gateways:`), das habe
ich nicht getestet. Den Header muss außerdem jeder Service in einer Aufrufkette weiterreichen,
wie bei mirrord und Telepresence.

Der Service-Port von `expose` heißt `tcp-80`. Istio behandelt ihn deshalb als TCP. Das Header-Routing
funktioniert trotzdem, weil die Route am Service `nginx` (Port `http`) hängt.

## 5. Steuerport absichern

Bei `expose` schützt das Token den Steuerport. Für die Fälle aus Fund 3 und als zweite Schicht:

```bash
kubectl apply -f istio/authz-deny-control-port.yaml
kubectl apply -f istio/sidecar-no-inbound-keepalive.yaml     # Fund 4

IP=$(kubectl -n ktunneltest get pod -l app.kubernetes.io/name=ktunnel-nginx -o jsonpath='{.items[0].status.podIP}')
kubectl -n ktunneltest exec curl -c curl -- \
  curl -s -o /dev/null -w '%{http_code}\n' --http2-prior-knowledge http://$IP:28688/
# 403
```

## 6. Fester Server ohne Create-Rechte (Manifest-Variante)

Darf ein Entwickler im Namespace keine Deployments, Services oder Secrets anlegen, installiert
ein Admin den Server einmalig aus [server/20-ktunnel-server.yaml](server/20-ktunnel-server.yaml).
Gegenüber dem, was `expose` anlegt, hat das Manifest:

- eine Readiness-Probe auf Port 28688,
- `runAsNonRoot`, `readOnlyRootFilesystem` und `seccompProfile: RuntimeDefault`,
- kleinere Ressourcen (10m/16Mi, Limit 200m/64Mi),
- Port 8080 statt 80, damit kein Sysctl nötig ist. Der Service bildet 80 auf 8080 ab, die
  VirtualService aus Abschnitt 4 passt also unverändert,
- kein Token. Deshalb gehören [istio/authz-deny-control-port.yaml](istio/authz-deny-control-port.yaml)
  und die Sidecar-Ressource zwingend dazu.

```bash
# Admin
kubectl apply -f server/
kubectl apply -f istio/authz-deny-control-port.yaml
kubectl apply -f istio/sidecar-no-inbound-keepalive.yaml
kubectl apply -f rbac/ktunnel-client.yaml
kubectl -n ktunneltest rollout status deploy/ktunnel-nginx --timeout=120s

# Entwickler
ktunnel expose -n ktunneltest ktunnel-nginx 8080:18080 --reuse
```

`--reuse` übernimmt Deployment und Service unverändert und warnt, dass der Tunnel weder
verschlüsselt noch authentifiziert ist:

```
--reuse is tunnelling through deployment ktunneltest/ktunnel-nginx as it stands, so this run is UNENCRYPTED and UNAUTHENTICATED
use the existing deployment ktunneltest/ktunnel-nginx as it is (1 replica(s), image docker.io/omrieival/ktunnel:v2.5.0); it will be neither modified nor deleted
On exit it will remove nothing: every object was already there, and is left as it is.
...
tunnel established
```

```bash
kubectl -n ktunneltest exec curl -c curl -- curl -s -H "x-ktunnel: $USER" http://nginx
# Antwort vom LOKALEN nginx-Container (via ktunnel)
```

Gleichwertig, aber ohne automatischen Reconnect bei Pod-Wechsel:

```bash
kubectl -n ktunneltest port-forward deploy/ktunnel-nginx 28688:28688 &
ktunnel client 8080:18080
```

Gegenprobe zu Fund 3: Ohne CLI des Entwicklers und ohne Policy kann sich ein fremder Pod als
Client anmelden:

```bash
kubectl delete -f istio/authz-deny-control-port.yaml
IP=$(kubectl -n ktunneltest get pod -l app.kubernetes.io/name=ktunnel-nginx -o jsonpath='{.items[0].status.podIP}')
kubectl -n ktunneltest run fremder-client --image=docker.io/omrieival/ktunnel:v2.5.0 \
  --restart=Never --labels=sidecar.istio.io/inject=false \
  --command -- /ktunnel/ktunnel client -H $IP 8080:nginx.ktunneltest.svc:80
kubectl -n ktunneltest exec curl -c curl -- curl -s -H "x-ktunnel: $USER" http://nginx
# Antwort aus dem CLUSTER ...   <- kam über den fremden Client, nicht über den Laptop

kubectl -n ktunneltest delete pod fremder-client
kubectl apply -f istio/authz-deny-control-port.yaml
# erneut starten: im Log des fremden Clients "PermissionDenied desc = RBAC: access denied"
```

## 7. Cluster-Pod erreicht den Laptop (`inject`)

`inject` fügt den Server als zusätzlichen Container in ein bestehendes Deployment ein. Die App
erreicht dann einen Dienst auf dem Laptop über `localhost:<port>`, z. B. eine lokale Datenbank
oder einen Mock. Das Deployment wird dafür neu ausgerollt.

```bash
ktunnel inject deployment -n ktunneltest nginx 9000:18080
# add the ktunnel container (docker.io/omrieival/ktunnel:v2.5.0) to deployment ktunneltest/nginx, which restarts its 1 pod(s)
# On exit it will remove that container from ktunneltest/nginx.
# ...
# tunnel established
```

In einem zweiten Terminal:

```bash
kubectl -n ktunneltest get pods -l app=nginx
# nginx-<id>   3/3   Running   (nginx + istio-proxy + ktunnel)
kubectl -n ktunneltest exec deploy/nginx -c nginx -- curl -s http://localhost:9000
# Antwort vom LOKALEN nginx-Container (via ktunnel)
kubectl -n ktunneltest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace ktunneltest)   <- Service unverändert
```

Istio leitet Verbindungen auf `127.0.0.1` nicht um, der Aufruf geht direkt an den
ktunnel-Container. Port 9000 ist aber auch über die Pod-IP offen (Fund 5):

```bash
IP=$(kubectl -n ktunneltest get pod -l app=nginx -o jsonpath='{.items[0].status.podIP}')
kubectl -n ktunneltest exec curl -c curl -- curl -s http://$IP:9000
# Antwort vom LOKALEN nginx-Container (via ktunnel)

kubectl apply -f istio/authz-deny-inject-ports.yaml
kubectl -n ktunneltest exec curl -c curl -- curl -s -o /dev/null -w '%{http_code}\n' http://$IP:9000
# 403
kubectl -n ktunneltest exec deploy/nginx -c nginx -- curl -s http://localhost:9000
# Antwort vom LOKALEN nginx-Container (via ktunnel)
```

`Ctrl+C` entfernt den Container wieder, das Deployment rollt ein zweites Mal aus. Mit
`--eject=false` bleibt der Container im Deployment.

## 8. Mit minimalen Rechten testen

Die Rollen habe ich mit eigenen ServiceAccounts geprüft. Für `expose` und `inject`
([rbac/ktunnel-cli.yaml](rbac/ktunnel-cli.yaml)):

| Ressource | Verben | Wofür |
|---|---|---|
| `apps/deployments` | get, create, delete | `expose` legt den Server an und löscht ihn |
| `apps/deployments` | update | `inject` und Eject |
| `services` | get, create, delete | `expose` |
| `secrets` | create, delete | Zertifikat und Token pro Lauf. Ohne die Regel läuft `expose` laut Doku mit Token in der Pod-Spec und ohne TLS weiter (nicht getestet) |
| `pods` | list | Pods des Deployments finden |
| `pods/portforward` | create | Verbindung CLI → Server. `get` war nicht nötig, ktunnel nutzt SPDY |

Für die Manifest-Variante ([rbac/ktunnel-client.yaml](rbac/ktunnel-client.yaml)) reicht Lesen:
`get` auf Deployment und Service `ktunnel-nginx` (per `resourceNames`), `get`/`list` auf Pods
und `create` auf `pods/portforward`. Das gilt für `ktunnel expose --reuse` und für
`kubectl port-forward` (kubectl 1.37).

```bash
kubectl apply -f rbac/ktunnel-cli.yaml

# kubeconfig mit dem Token des ServiceAccounts ktunnel-cli bauen
kubectl config view --minify --raw > /tmp/kc-ktunnel
TOKEN=$(kubectl -n ktunneltest create token ktunnel-cli --duration=1h)
KUBECONFIG=/tmp/kc-ktunnel kubectl config set-credentials ktunnel-cli --token="$TOKEN"
KUBECONFIG=/tmp/kc-ktunnel kubectl config set-context --current --user=ktunnel-cli
KUBECONFIG=/tmp/kc-ktunnel kubectl auth can-i --list -n ktunneltest

KUBECONFIG=/tmp/kc-ktunnel ktunnel expose -n ktunneltest ktunnel-dev 80:18080
KUBECONFIG=/tmp/kc-ktunnel ktunnel inject deployment -n ktunneltest nginx 9000:18080
```

Für die Manifest-Variante dasselbe mit `rbac/ktunnel-client.yaml` und dem ServiceAccount
`ktunnel-client`, dann `KUBECONFIG=/tmp/kc-ktunnel ktunnel expose -n ktunneltest ktunnel-nginx
8080:18080 --reuse`.

Das Upstream-Repo liefert eine eigene [docs/rbac.yaml](https://github.com/omrikiei/ktunnel/blob/v2.5.0/docs/rbac.yaml)
mit etwas mehr Verben (`patch` auf Deployments, `update`/`patch` auf Services, `get`/`update` auf Secrets).

## 9. Eigene Images aus interner Registry

> Nicht gegen eine interne Registry getestet.

Das Server-Image setzt man bei `expose` und `inject` mit `-i`:

```bash
VERSION=$(ktunnel version)
REGISTRY=registry.internal/ktunnel

docker pull ghcr.io/omrikiei/ktunnel:v$VERSION
docker tag  ghcr.io/omrikiei/ktunnel:v$VERSION $REGISTRY/ktunnel:v$VERSION
docker push $REGISTRY/ktunnel:v$VERSION

ktunnel expose -n ktunneltest ktunnel-nginx 80:18080 -i $REGISTRY/ktunnel:v$VERSION
ktunnel inject deployment -n ktunneltest nginx 9000:18080 -i $REGISTRY/ktunnel:v$VERSION
```

Der Tag sollte der CLI-Version entsprechen. Ein Server-Image älter als 2.4 versteht kein Token
und kein TLS, die CLI läuft dann laut Changelog ungeschützt weiter. Eine Option für
Pull-Secrets hat ktunnel nicht. `expose` startet den Pod mit dem ServiceAccount `default`, das
Secret muss also dort hängen:

```bash
kubectl -n ktunneltest create secret docker-registry ktunnel-registry \
  --docker-server=registry.internal --docker-username=<user> --docker-password=<token>
kubectl -n ktunneltest patch serviceaccount default \
  -p '{"imagePullSecrets":[{"name":"ktunnel-registry"}]}'
```

Bei `inject` gilt der ServiceAccount des App-Deployments. In der Manifest-Variante trägt man
Image und `imagePullSecrets` direkt in [server/20-ktunnel-server.yaml](server/20-ktunnel-server.yaml)
ein.

## 10. ktunnel mit OpenShift (`oc`)

> Nicht gegen ein OpenShift-Cluster getestet. Der Abschnitt überträgt die obigen Ergebnisse
> auf die OpenShift-Eigenheiten, siehe auch [ovintegration/](../../ovintegration/).

ktunnel liest die kubeconfig wie `kubectl`, `oc login` reicht also:

```bash
oc login --server=https://api.<cluster>:6443
oc project ktunneltest
```

- **SCC.** Laut Changelog läuft `expose` seit 2.5.0 unter `restricted-v2`: Der Container setzt
  kein `runAsUser` mehr, verwirft alle Capabilities und verbietet Privilege Escalation. In
  Mesh-Namespaces haben die ServiceAccounts wegen des Istio-Sidecars meist ohnehin `anyuid`. Mit
  1.6.1 scheiterte `expose` laut Changelog auf OpenShift an `runAsUser: 1000`.
- **Ports unter 1024.** Dafür setzt ktunnel den Sysctl `net.ipv4.ip_unprivileged_port_start`.
  Ob die SCC ihn zulässt, habe ich nicht geprüft. Sicherer ist ein Port ab 1024, also
  `ktunnel expose ... 8080:18080`. Der Service heißt dann `tcp-8080` mit Port 8080, die
  `destination.port.number` im VirtualService muss entsprechend 8080 sein.
- **Manifest-Variante.** [server/20-ktunnel-server.yaml](server/20-ktunnel-server.yaml) setzt
  kein `runAsUser` und nutzt Port 8080. Sie sollte unverändert unter `restricted-v2` laufen.
- **Lokal Podman.** ktunnel selbst braucht keine Container-Runtime. Der lokale Dienst kann also
  mit Podman laufen, es zählt nur der Port auf `localhost`.

## Aufräumen

```bash
kubectl delete -f istio/ --ignore-not-found
kubectl delete -f rbac/ --ignore-not-found
kubectl delete -f server/ --ignore-not-found
kubectl -n ktunneltest delete pod fremder-client --ignore-not-found
kubectl delete -f test/curl-pod.yaml --ignore-not-found
kubectl delete -f manifests/ --ignore-not-found     # löscht auch den Namespace ktunneltest
kubectl get deploy,svc,secret -A | grep ktunnel     # sollte leer sein

docker rm -f nginx-local
```

`kill -9` auf die CLI überspringt das Aufräumen. Deployment, Service und Secret von `expose` bzw.
der Sidecar von `inject` bleiben dann stehen und müssen von Hand weg:

```bash
kubectl -n ktunneltest delete deploy,svc,secret ktunnel-nginx --ignore-not-found
kubectl replace -f manifests/10-nginx-deployment.yaml     # entfernt einen liegengebliebenen inject-Sidecar
```

Auf einem kind-Cluster laufen die Pod-Prozesse auf demselben Host wie die CLI. `pkill ktunnel`
beendet dort auch den Server im Pod. Die CLI deshalb mit `Ctrl+C` oder per PID beenden.
