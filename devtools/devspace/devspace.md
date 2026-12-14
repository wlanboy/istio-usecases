# DevSpace mit Istio: lokalen Stand in einen Cluster-Pod synchronisieren

[DevSpace](https://github.com/devspace-sh/devspace) (Open Source, Loft Labs) arbeitet anders als
mirrord, Telepresence und ktunnel. Es leitet keinen Traffic zum Laptop um. Der Code läuft weiter
im Cluster, DevSpace synchronisiert nur lokale Dateien in einen Container und hält dazu
Port-Forward und Log-Stream offen. Mit `patches` im `dev`-Abschnitt ersetzt `devspace dev` den
Pod vorher durch eine angepasste Kopie.

Der Aufbau ist derselbe wie in [mirrord/mirrord.md](../mirrord/mirrord.md),
[telepresence/telepresence.md](../telepresence/telepresence.md) und
[ktunnel/ktunnel.md](../ktunnel/ktunnel.md). Ein `nginx`-Deployment läuft im Istio-Mesh
(Namespace `devspacetest`), und der lokale Stand von `local/index.html` soll die Requests an den
Service `nginx` beantworten. Statt eines lokalen Containers liefert hier der Cluster-Pod die
Datei aus, die DevSpace hineinkopiert hat.

Getestet habe ich mit DevSpace 6.3.21, kind (Kubernetes 1.37) und Istio 1.32.0 (Sidecar-Modus,
Profil `minimal`).

## Architektur

```
curl-Pod (Mesh) --mTLS--> Service nginx (Selector app=nginx)
                               │
                               ▼
                    nginx-devspace-Pod (Deployment nginx-devspace, Kopie von nginx)
                     ├─ istio-proxy (normaler Sidecar: mTLS, AuthorizationPolicies, Egress)
                     └─ nginx
                          ├─ /usr/share/nginx/html  (emptyDir statt ConfigMap, per Patch)
                          └─ /tmp/devspacehelper    (Sync-Gegenstelle, per pods/exec hochgeladen)
                                   ▲
                                   │  pods/exec (tar + Helper)       pods/portforward
                                   │                                       │
                     devspace dev (lokal) ── ./local          localhost:18080 -> 8080

Deployment nginx: auf 0 Replicas skaliert, Annotation devspace.sh/replicas: "1"
```

- Stehen im `dev`-Abschnitt `patches` (oder `devImage` usw.), ersetzt DevSpace den Pod. Es
  merkt sich die Replica-Zahl am Original (`devspace.sh/replicas`), skaliert es auf 0 und legt
  das Deployment `nginx-devspace` an. Die Kopie hat dieselbe Pod-Spec plus Patches, Strategie
  `Recreate` und das zusätzliche Label `devspace.sh/replaced: "true"`.
- Die Kopie behält das Label `app=nginx`. Der Service `nginx` wählt sie deshalb aus, und
  Istio injiziert den Sidecar wie bei jedem anderen Pod im Namespace (2/2). Es gibt keinen
  Abgriff und keine iptables-Regeln von DevSpace. mTLS, AuthorizationPolicies und
  Egress-Regeln gelten unverändert, auch für ausgehende Verbindungen der Anwendung.
- Für den Sync lädt die CLI per `pods/exec` den Helper nach `/tmp/devspacehelper` (22 MB) in
  den Container. Er beobachtet das Zielverzeichnis mit inotify, Dateien gehen per `tar` hin und
  her.
- Port-Forward (`ports`) und Log-Stream (`logs`) laufen über die Kube-API. Im Log stehen die
  Requests aus dem Mesh mit Quelle `127.0.0.6`, also über den `istio-proxy`.
- Ihren Zustand legt DevSpace als ConfigMap `devspace-dependencies` und Secret
  `devspace-cache-<name aus devspace.yaml>` ab, und zwar im Namespace des kube-Kontexts, nicht
  im Ziel-Namespace (siehe Fund 4).

[devspace-copy.yaml](devspace-copy.yaml) ersetzt nichts. DevSpace deployt dort per
`kubectl apply` ein eigenes Deployment `nginx-dev` mit Service, und ein VirtualService routet nur
markierte Requests dorthin (Abschnitt 4).

## Was braucht man?

Im Cluster wird nichts dauerhaft installiert, also keine CRDs, kein Operator und kein Webhook.
DevSpace startet keine privilegierten Pods. Die Kopie läuft mit derselben Pod-Spec und
demselben ServiceAccount wie das Original.

| Was | Wo | Anmerkung |
|---|---|---|
| `devspace` CLI | lokal | Binary von den [GitHub-Releases](https://github.com/devspace-sh/devspace/releases) |
| `kubectl` | lokal | nur für [devspace-copy.yaml](devspace-copy.yaml). DevSpace ruft für `deployments.*.kubectl` das lokale `kubectl apply` auf |
| `tar` im Ziel-Container | Cluster | ohne `tar` scheitert der Sync (Fund 5). Images ohne Shell-Werkzeuge (scratch, distroless) gehen nicht |
| beschreibbares Zielverzeichnis | Cluster | ConfigMap-Volumes sind read-only. [devspace.yaml](devspace.yaml) ersetzt das Volume `html` deshalb per Patch durch ein `emptyDir` |
| RBAC für den Entwickler | Cluster | siehe [rbac/devspace-user.yaml](rbac/devspace-user.yaml) und Abschnitt 5 |

Ein eigenes Image für den Helper braucht es nicht. Die CLI lädt ihn selbst in den Pod. Das
funktionierte auch mit `outboundTrafficPolicy: REGISTRY_ONLY` im Namespace, als der Pod
`github.com` nicht erreichen konnte. Ein Spiegeln in eine interne Registry wie bei mirrord und
Telepresence entfällt.

## Vergleich mit mirrord, Telepresence und ktunnel (jeweils OSS)

| | mirrord | Telepresence | ktunnel | DevSpace |
|---|---|---|---|---|
| Wo läuft der Code | lokal | lokal | lokal | im Cluster-Pod, lokal liegt nur der Quelltext |
| Dauerhaft im Cluster | nichts | traffic-manager, ClusterRole, Webhook | nichts | nichts. ConfigMap und Secret als Zustand |
| Ziel-Pod | unverändert | Sidecar-Modus: Neustart mit Agent | `expose`: unverändert | ersetzt: Original auf 0, Kopie `nginx-devspace`. Kopie-Variante: unverändert |
| Privilegierte Pods | Agent mit `SYS_ADMIN`, `NET_ADMIN`, `hostPID` | Init-Container mit `NET_ADMIN` | keine | keine |
| Istio für die Anwendung | Inbound hinter dem Sidecar, Outbound über den Pod | Outbound am `istio-proxy` vorbei | Outbound lokal | normaler Pod im Mesh, alles über den `istio-proxy` |
| Header-Filter | im Agent | im traffic-agent | im VirtualService | nur Kopie-Variante, im VirtualService |
| Mirror | ja | `wiretap` | nein | nein |
| Anforderungen an Images | lokal nur glibc | keine | keine | Ziel-Container braucht `tar` |
| Rechte des Entwicklers | Job, Pod-Log, Port-Forward | Port-Forward auf `traffic-manager-0` | Deployment, Service und Secret anlegen | Deployments anlegen, patchen, löschen, dazu `pods/exec` |
| Mehrere Entwickler auf einem Ziel | keine Sperre ohne Operator | traffic-manager erkennt Konflikte | ein Server pro Entwickler | Ersetzen nur einmal pro Deployment. Kopie-Variante: eine Kopie pro Entwickler |
| Nach Session-Ende | Agent-Job räumt sich auf | Sidecar bleibt bis `uninstall` | `expose` räumt auf | Kopie bleibt bis `devspace reset pods` bzw. `purge` (Fund 1) |

DevSpace passt, wenn die Anwendung im Container gebaut oder neu geladen werden kann:
interpretierte Sprachen, Hot-Reload-Server, statische Dateien. Für kompilierte Sprachen muss
der Build im Container laufen (passendes `devImage` mit Toolchain) oder man synchronisiert fertige
Binaries. Debugger und IDE laufen nicht lokal gegen den Prozess wie bei mirrord oder Telepresence.

Mit Istio ist DevSpace von den vier Werkzeugen am wenigsten auffällig, weil die Anwendung ein
gewöhnlicher Pod im Mesh bleibt. Im Ersetzen-Modus bekommt dafür jeder
Aufrufer des Services den Entwicklungsstand, die Kopie überlebt das Ende der Session, und die
nötigen Rechte erlauben, im Namespace beliebige Deployments anzulegen (Abschnitt 5).

## Funde

### 1. Beenden setzt nichts zurück

Nach `Ctrl+C` (SIGINT) und auch nach SIGTERM blieb der Cluster im ersetzten Zustand:

```
NAME             READY   UP-TO-DATE   AVAILABLE
nginx            0/0     0            0
nginx-devspace   1/1     1            1
```

Der Service lieferte weiter den zuletzt synchronisierten Stand aus. Das Original kommt erst mit
`devspace reset pods` (bzw. `devspace purge`) zurück, siehe Abschnitt 3. Wer das vergisst,
lässt seinen Entwicklungsstand für alle Aufrufer im Namespace stehen.

### 2. Abbruch mitten im Ersetzen legt den Service lahm

DevSpace skaliert zuerst das Original herunter und legt danach die Kopie an. Im RBAC-Test
fehlte zunächst `create` auf Deployments:

```
start_dev: replace pod: create deployment: deployments.apps is forbidden: User
"system:serviceaccount:devspacetest:devspace-dev" cannot create resource "deployments" ...
fatal exit status 1
```

Danach stand `nginx` auf `0/0`, eine Kopie gab es nicht, und Requests an den Service bekamen
`503`. Ein Rollback macht DevSpace nicht. Abhilfe ist `devspace reset pods` oder
`kubectl -n devspacetest scale deploy/nginx --replicas=1`.

Im Normalfall gab es beim Umschalten keine Fehler. Während `devspace dev` und
`devspace reset pods` habe ich alle 200 ms aus dem Mesh angefragt, alle 189 bzw. 119 Requests
lieferten `200` (ein Replica, kind).

### 3. Erneutes Apply des Originals führt zu zwei Versionen hinter dem Service

Während der Ersetzung habe ich `kubectl apply -f manifests/10-nginx-deployment.yaml` ausgeführt,
so wie es eine CI-Pipeline oder ein GitOps-Werkzeug mit Self-Heal tun würde. `replicas: 1` aus
dem Manifest hebt die Skalierung auf 0 auf:

```
NAME             READY   UP-TO-DATE   AVAILABLE
nginx            1/1     1            1
nginx-devspace   1/1     1            1
```

Von sechs Requests kamen vier vom Entwicklungsstand und zwei vom Original. Beide Deployments
tragen `app=nginx`, der Service verteilt also auf beide. In Namespaces, die per Argo CD oder
Pipeline verwaltet werden, ist der Ersetzen-Modus deshalb ungeeignet. Dort die Kopie-Variante
nutzen.

### 4. Zustand landet im Default-Namespace des kube-Kontexts

Mit einem kubeconfig-Kontext ohne Namespace meldete DevSpace `Using namespace 'default'`. Ziel
war trotzdem `devspacetest`, weil der `dev`-Abschnitt den Namespace selbst setzt. Die ConfigMap
`devspace-dependencies` und das Secret `devspace-cache-nginx-dev` lagen aber in `default`.
Gehören die Rechte des Entwicklers nur zu `devspacetest`, scheitert das. Deshalb immer mit
`-n devspacetest` aufrufen oder den Namespace im Kontext setzen.

Der Secret-Name hängt am `name:` der jeweiligen `devspace.yaml`. Die `resourceNames` in
[rbac/devspace-user.yaml](rbac/devspace-user.yaml) müssen dazu passen (`devspace-cache-nginx-dev`,
`devspace-cache-nginx-dev-copy`).

### 5. Sync braucht `tar` im Container

Gegen ein Deployment mit `registry.k8s.io/pause:3.10` (nur ein statisches Binary) brach der Sync
sofort ab:

```
start_dev: start sync: exec: ... exec failed: unable to start container process:
exec: "tar": executable file not found in $PATH
```

Die Einschränkung betrifft den Ziel-Container im Cluster. Für Distroless- oder Scratch-Images
setzt man im Ersetzen-Modus per `devImage` ein Entwicklungs-Image mit Werkzeugen ein. Das habe
ich nicht getestet.

### 6. VirtualService überlebt `purge`

`devspace purge` mit [devspace-copy.yaml](devspace-copy.yaml) löscht Deployment und Service
`nginx-dev`. Der VirtualService aus [istio/vs-header-routing.yaml](istio/vs-header-routing.yaml)
gehört nicht zum DevSpace-Projekt und bleibt stehen. Markierte Requests bekamen danach `503`, bis
der VirtualService gelöscht war.

### 7. Weitere Beobachtungen

- Der Helper liegt im Pod als `/tmp/devspacehelper` mit Rechten `0777`. Jeder Prozess im
  Container könnte ihn ersetzen. Im Entwicklungs-Pod ist das vertretbar, ein Grund mehr, die
  Kopie nach der Session zu entfernen.
- Das Ersetzen ändert das Original-Deployment nur über `replicas` und die Annotation
  `devspace.sh/replicas`. Das Pod-Template bleibt gleich, ein späteres `reset` stellt also genau
  den alten Stand her.
- Ein Pod ohne Sidecar bekam auch mit Header `x-devspace` die Antwort aus dem Cluster. Das
  Header-Routing greift wie bei ktunnel nur für Aufrufer mit `istio-proxy`. Den Header muss
  außerdem jeder Service in einer Aufrufkette weiterreichen.

## Dateien

| Datei | Inhalt |
|---|---|
| [manifests/00-namespace.yaml](manifests/00-namespace.yaml) | Namespace `devspacetest` mit `istio-injection: enabled` |
| [manifests/05-nginx-html.yaml](manifests/05-nginx-html.yaml) | ConfigMap mit `index.html` "Antwort aus dem CLUSTER" |
| [manifests/10-nginx-deployment.yaml](manifests/10-nginx-deployment.yaml) | `nginxinc/nginx-unprivileged:1.30-trixie`, 1 Replica, Port 8080, ohne root |
| [manifests/11-nginx-service.yaml](manifests/11-nginx-service.yaml) | Service `nginx` Port 80 auf `targetPort` 8080 |
| [test/curl-pod.yaml](test/curl-pod.yaml) | Test-Client im Mesh |
| [local/index.html](local/index.html) | lokaler Stand: "Antwort vom LOKALEN Stand (per DevSpace-Sync in den Pod kopiert)" |
| [devspace.yaml](devspace.yaml) | Ersetzen-Modus: Pod von `nginx` ersetzen, `html` als `emptyDir`, Sync, Port 18080, Logs |
| [devspace-copy.yaml](devspace-copy.yaml) | Kopie-Variante: eigenes Deployment `nginx-dev` deployen, Sync, Port 18081, Logs |
| [dev-copy/20-nginx-dev.yaml](dev-copy/20-nginx-dev.yaml) | Deployment und Service `nginx-dev` für die Kopie-Variante |
| [istio/vs-header-routing.yaml](istio/vs-header-routing.yaml) | VirtualService: Header `x-devspace: ${DEV_USER}` → `nginx-dev`, Rest → `nginx` |
| [rbac/devspace-user.yaml](rbac/devspace-user.yaml) | minimale Rechte für beide Varianten + Test-ServiceAccount `devspace-dev` |

## Voraussetzungen

- Kubernetes-Cluster mit Istio (Sidecar-Injection)
- `kubectl` mit gültigem Kontext
- `devspace` CLI lokal

DevSpace installieren:

```bash
curl -fsSL -o ~/.local/bin/devspace \
  https://github.com/devspace-sh/devspace/releases/latest/download/devspace-linux-amd64
chmod +x ~/.local/bin/devspace
devspace version
# DevSpace version : 6.3.21
```

## 1. Cluster-Seite deployen

```bash
cd devtools/devspace
kubectl apply -f manifests/
kubectl apply -f test/curl-pod.yaml
kubectl -n devspacetest rollout status deploy/nginx --timeout=120s
kubectl -n devspacetest wait --for=condition=Ready pod/curl --timeout=120s
kubectl -n devspacetest get pods      # beide Pods 2/2 (App + istio-proxy)

kubectl -n devspacetest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace devspacetest)
```

## 2. Pod ersetzen und synchronisieren

[devspace.yaml](devspace.yaml):

```yaml
version: v2beta1
name: nginx-dev

dev:
  nginx:
    namespace: devspacetest
    labelSelector:
      app: nginx
    container: nginx
    patches:
      - op: replace
        path: spec.volumes.name=html
        value:
          name: html
          emptyDir: {}
    sync:
      - path: ./local:/usr/share/nginx/html
    ports:
      - port: "18080:8080"
    logs:
      enabled: true
```

| Schlüssel | Bedeutung |
|---|---|
| `name` | Projektname. Bestimmt den Namen des Cache-Secrets `devspace-cache-<name>` |
| `dev.nginx.labelSelector` | wählt den Pod, hier über das Label des Deployments `nginx` |
| `container` | Container im Pod, in den DevSpace synchronisiert. Der Pod hat zwei Container (App und `istio-proxy`) |
| `patches` | JSON-Patch auf die Pod-Spec. Sobald Patches da sind, ersetzt DevSpace den Pod durch `nginx-devspace` |
| `sync` | lokales Verzeichnis `:` Pfad im Container, in beide Richtungen |
| `ports` | Port-Forward `lokal:Container` |
| `logs.enabled` | streamt das Log des Containers ins Terminal |

Starten:

```bash
devspace dev -n devspacetest
# info Using namespace 'devspacetest'
# dev:nginx Waiting for pod to become ready...
# dev:nginx Selected pod nginx-devspace-<id>
# dev:nginx ports Port forwarding started on: 18080 -> 8080
# dev:nginx sync  Sync started on: ./local <-> /usr/share/nginx/html
# dev:nginx sync  Initial sync completed
```

In einem zweiten Terminal:

```bash
kubectl -n devspacetest get deploy
# nginx            0/0
# nginx-devspace   1/1

kubectl -n devspacetest exec curl -c curl -- curl -s http://nginx
# Antwort vom LOKALEN Stand (per DevSpace-Sync in den Pod kopiert)
curl -s localhost:18080
# Antwort vom LOKALEN Stand (per DevSpace-Sync in den Pod kopiert)
```

Eine Änderung an `local/index.html` ist nach ein bis zwei Sekunden im Cluster sichtbar:

```bash
echo "Neuer Stand $(date +%T)" > local/index.html
kubectl -n devspacetest exec curl -c curl -- curl -s http://nginx
# Neuer Stand 07:49:03
git checkout local/index.html
```

Diese Variante leitet den gesamten Traffic des Services auf den Entwicklungsstand um. In einem
geteilten Cluster deshalb die Kopie-Variante aus Abschnitt 4 nutzen.

## 3. Zurücksetzen

`devspace dev` mit `Ctrl+C` beenden. Das allein setzt nichts zurück (Fund 1):

```bash
devspace reset pods -n devspacetest
# info Scaling up Deployment nginx...
# done Successfully reset 1 pods
kubectl -n devspacetest rollout status deploy/nginx --timeout=120s
kubectl -n devspacetest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace devspacetest)
```

ConfigMap `devspace-dependencies` und Secret `devspace-cache-nginx-dev` bleiben im Namespace
liegen. Sie stören nicht und werden beim nächsten Start wiederverwendet.

## 4. Eigene Kopie mit Header-Routing

[devspace-copy.yaml](devspace-copy.yaml) lässt das Deployment `nginx` in Ruhe. DevSpace deployt
[dev-copy/20-nginx-dev.yaml](dev-copy/20-nginx-dev.yaml) als eigenes Deployment `nginx-dev` mit
Service und synchronisiert dorthin:

```yaml
deployments:
  nginx-dev:
    namespace: devspacetest
    kubectl:
      manifests:
        - dev-copy/

dev:
  nginx-dev:
    namespace: devspacetest
    labelSelector:
      app: nginx-dev
    container: nginx
    sync:
      - path: ./local:/usr/share/nginx/html
    ports:
      - port: "18081:8080"
```

Patches braucht es nicht, das Manifest bringt das `emptyDir` schon mit. Die Konfigurationsdatei
wählt man über `DEVSPACE_CONFIG`:

```bash
DEVSPACE_CONFIG=devspace-copy.yaml devspace dev -n devspacetest
# deploy:nginx-dev Applying manifests with kubectl...
# deploy:nginx-dev deployment.apps/nginx-dev created
# dev:nginx-dev Selected pod nginx-dev-<id>
# dev:nginx-dev sync  Initial sync completed
```

Der VirtualService ([istio/vs-header-routing.yaml](istio/vs-header-routing.yaml)) schickt Requests
mit Header `x-devspace: <eigener $USER>` an `nginx-dev` und alles andere an `nginx`. Er gehört
nicht zum DevSpace-Projekt und wird separat angelegt:

```bash
sed "s|\${DEV_USER}|$USER|" istio/vs-header-routing.yaml | kubectl apply -f -

kubectl -n devspacetest exec curl -c curl -- curl -s http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace devspacetest)
kubectl -n devspacetest exec curl -c curl -- curl -s -H "x-devspace: $USER" http://nginx
# Antwort vom LOKALEN Stand (per DevSpace-Sync in den Pod kopiert)
kubectl -n devspacetest exec curl -c curl -- curl -s -H "x-devspace: andere" http://nginx
# Antwort aus dem CLUSTER (Pod im Namespace devspacetest)
```

Mehrere Entwickler bräuchten je eine eigene Kopie mit eigenem Namen und je eine Route im
VirtualService. Die Datei hier ist auf einen Entwickler ausgelegt.

Entfernen, VirtualService zuerst (Fund 6):

```bash
kubectl -n devspacetest delete virtualservice nginx
DEVSPACE_CONFIG=devspace-copy.yaml devspace purge -n devspacetest
# purge:nginx-dev Deleting deployment nginx-dev...
# purge:nginx-dev Successfully deleted deployment nginx-dev
```

## 5. Mit minimalen Rechten testen

Die Role in [rbac/devspace-user.yaml](rbac/devspace-user.yaml) habe ich wie bei mirrord
schrittweise mit einem ServiceAccount ermittelt. Jede fehlende Regel führte zu einem konkreten
Fehler.

| Ressource | Verben | Wofür |
|---|---|---|
| `pods` | get, list, watch | Pod über den `labelSelector` finden und auf Ready warten |
| `pods/exec` | get, create | Helper hochladen und Sync |
| `pods/log` | get | `logs.enabled` |
| `pods/portforward` | get, create | `ports` |
| `configmaps` `devspace-dependencies` | get, update, patch | Zustand von DevSpace |
| `secrets` `devspace-cache-nginx-dev`, `devspace-cache-nginx-dev-copy` | get, update, patch | Cache pro Projekt |
| `configmaps`, `secrets` | create | beim ersten Start. `create` lässt sich nicht per `resourceNames` einschränken |
| `apps/deployments` | get, list, watch | Ersetzen: `list Deployments` ist der erste Schritt |
| `apps/deployments` | patch | Ersetzen: Original auf 0 skalieren |
| `apps/deployments` | create | Ersetzen: Kopie `nginx-devspace` anlegen. Kopie-Variante: `kubectl apply` |
| `apps/deployments` | delete | `devspace reset pods` und `purge` |
| `services` | get, list, watch, create, patch, delete | nur Kopie-Variante. `kubectl apply` liest den Service vor dem Anlegen |

Die Regeln für Deployments lassen sich nicht auf einzelne Namen einschränken, weil `create` und
`list` keine `resourceNames` kennen. Wer Deployments anlegen darf, kann im Namespace beliebige
Pods starten, auch mit jedem dortigen ServiceAccount. Die Role gehört deshalb nur in
Entwicklungs-Namespaces. Den VirtualService für Abschnitt 4 legt in diesem Aufbau ein Admin an.
Sollen Entwickler ihn selbst verwalten, brauchen sie zusätzlich Rechte auf
`networking.istio.io/virtualservices`.

```bash
kubectl apply -f rbac/devspace-user.yaml

# kubeconfig mit dem Token des ServiceAccounts devspace-dev bauen
kubectl config view --minify --raw > /tmp/kc-devspace
TOKEN=$(kubectl -n devspacetest create token devspace-dev --duration=1h)
KUBECONFIG=/tmp/kc-devspace kubectl config set-credentials devspace-dev --token="$TOKEN"
KUBECONFIG=/tmp/kc-devspace kubectl config set-context --current --user=devspace-dev --namespace=devspacetest
KUBECONFIG=/tmp/kc-devspace kubectl auth can-i --list -n devspacetest

KUBECONFIG=/tmp/kc-devspace devspace dev -n devspacetest
KUBECONFIG=/tmp/kc-devspace devspace reset pods -n devspacetest
KUBECONFIG=/tmp/kc-devspace DEVSPACE_CONFIG=devspace-copy.yaml devspace dev -n devspacetest
KUBECONFIG=/tmp/kc-devspace DEVSPACE_CONFIG=devspace-copy.yaml devspace purge -n devspacetest
```

## 6. DevSpace mit OpenShift (`oc`)

> Nicht gegen ein OpenShift-Cluster getestet. Der Abschnitt überträgt die obigen Ergebnisse
> auf die OpenShift-Eigenheiten, siehe auch [ovintegration/](../../ovintegration/).

DevSpace liest die kubeconfig wie `kubectl`, `oc login` reicht also:

```bash
oc login --server=https://api.<cluster>:6443
oc project devspacetest
```

- **SCC.** DevSpace startet keine eigenen Pods mit Sonderrechten. Die Kopie hat dieselbe Pod-Spec
  und denselben ServiceAccount wie das Original und bekommt damit dieselbe SCC. Was das Original
  im Mesh braucht (z. B. `anyuid` für den Sidecar), reicht auch für die Kopie. Außer der Role
  muss ein Admin für DevSpace nichts freischalten.
- **Zufällige UID.** Der Helper schreibt nach `/tmp`, der Sync in das Zielverzeichnis. Beide
  müssen für die UID des Containers beschreibbar sein. Ein `emptyDir` ist das unter
  `restricted-v2`.
- **`tar` im Image.** Bei Minimal-Images (z. B. UBI micro) vorher prüfen, ob `tar` enthalten ist
  (Fund 5).
- **Kopie-Variante bevorzugen.** OpenShift-Cluster sind meist geteilt und oft per GitOps
  verwaltet (Fund 3).

## Aufräumen

```bash
devspace reset pods -n devspacetest
kubectl -n devspacetest delete virtualservice nginx --ignore-not-found
DEVSPACE_CONFIG=devspace-copy.yaml devspace purge -n devspacetest
kubectl delete -f rbac/devspace-user.yaml --ignore-not-found
kubectl delete -f test/curl-pod.yaml --ignore-not-found
kubectl delete -f manifests/ --ignore-not-found     # löscht auch den Namespace devspacetest
kubectl get cm,secret -A | grep devspace            # sollte leer sein, sonst auch in "default" nachsehen
```

Findet `devspace reset pods` die Kopie nicht, etwa weil der Cache in einem anderen Namespace liegt
(Fund 4), setzt man von Hand zurück:

```bash
kubectl -n devspacetest delete deploy nginx-devspace --ignore-not-found
kubectl -n devspacetest scale deploy/nginx --replicas=1
```
