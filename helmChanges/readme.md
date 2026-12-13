# Istio: Änderungen an Helm-Repo, Registry und Images

Istio zieht seine Release-Artefakte von Google Cloud zu eigenen Adressen um. Am
**16. Dezember 2026, 15:00 UTC** schaltet das Projekt die alten Speicherorte ab. Wer danach noch
`istio-release.storage.googleapis.com`, `gcr.io/istio-release` oder `registry.istio.io/release`
verwendet, kann weder Charts noch Images ziehen.

Diese Seite listet für die Versionen 1.26 bis 1.32, wo Charts und Images liegen und welche
Werte die Charts per Default setzen. Die Tabellen sind am 13.12.2026 mit `helm show values`
gegen das neue Repo erstellt, die Befehle dazu stehen [unten](#selbst-nachprüfen). Die
Quellen stehen [am Ende](#quellen).

## Alt und neu

| Artefakt                          | Alt (wird abgeschaltet)                                  | Neu                                           |
|-----------------------------------|----------------------------------------------------------|-----------------------------------------------|
| Helm-Repo (HTTP)                  | `https://istio-release.storage.googleapis.com/charts`    | `https://blob.istio.io/istio-release/charts`  |
| Helm-Charts (OCI)                 | `oci://gcr.io/istio-release/charts`                      | `oci://ghcr.io/istio/release/charts`          |
| Container-Images                  | `gcr.io/istio-release`, `registry.istio.io/release`      | `docker.io/istio`                             |
| istioctl, RPM/DEB, Quellcode, SBOM | `https://istio-release.storage.googleapis.com/releases` | `https://blob.istio.io/istio-release/releases` |
| Signaturschlüssel (ab 1.31.1)     | `https://istio.io/misc/istio-key.pub`                    | `https://istio.io/misc/istio-key-v2.pub`      |

`blob.istio.io` antwortet mit einem Redirect (308) auf `istio-release.r2.istio.io`. Helm folgt dem
Redirect ohne weitere Einstellung. Eine Firewall oder ein Proxy muss aber beide Hostnamen
freigeben.

Das neue Repo enthält alle Versionen ab 1.12, auch die alten. Man muss also nicht auf eine neue
Istio-Version wechseln, um das Repo umzustellen.

Stand 13.12.2026 antwortet das alte Helm-Repo bereits mit `403`.

## Versionen im Überblick

| Version         | Chart im alten Repo | Chart im neuen Repo / ghcr.io | Default `global.hub` im Chart | Images auf `docker.io/istio` |
|-----------------|---------------------|-------------------------------|-------------------------------|------------------------------|
| 1.26.x bis 1.29.x | ja                  | ja                            | `docker.io/istio`             | ja                           |
| 1.30.0 bis 1.30.8 | ja                  | ja                            | **`registry.istio.io/release`** | ja                         |
| 1.30.9          | nicht geprüft¹      | ja                            | `docker.io/istio`             | ja                           |
| 1.31.x          | **nein**            | ja                            | `docker.io/istio`             | ja                           |
| 1.32.x          | **nein**            | ja                            | `docker.io/istio`             | ja                           |

¹ 1.30.9 erschien am 02.12.2026. Das alte Repo war am 13.12. nicht mehr erreichbar, ob die
Version dort noch veröffentlicht wurde, ließ sich nicht prüfen.

Daraus folgen drei Bruchstellen:

1. **Ab 1.31 gibt es keine Charts mehr im alten Repo.** `helm upgrade` auf 1.31 oder 1.32 schlägt
   mit dem alten Repo fehl (`chart "istiod" matching 1.31.x not found in istio index`), auch wenn
   das Repo noch erreichbar ist.
2. **1.30.0 bis 1.30.8 ziehen Images aus `registry.istio.io/release`.** Das gilt auch, wenn der
   Chart schon aus dem neuen Repo kommt, denn der Default steht in der `values.yaml` des Charts.
   Nach dem 16.12. starten neue Pods mit `ImagePullBackOff`, Sidecars eingeschlossen. Abhilfe:
   auf 1.30.9 oder neuer gehen oder `global.hub=docker.io/istio` setzen.
3. **Ab 1.31.1 sind die Artefakte mit einem neuen Schlüssel signiert.** Wer Signaturen prüft,
   braucht `istio-key-v2.pub`.

## Chart-Namen und Image-Namen

Zwischen 1.26 und 1.32 hat sich an den Namen nichts geändert. Es ändert sich nur der Ort.

| Chart     | Image (`<hub>/<name>:<version>`)              | Anmerkung                                                     |
|-----------|-----------------------------------------------|---------------------------------------------------------------|
| `base`    | keins                                         | nur CRDs und Cluster-Rollen                                   |
| `istiod`  | `pilot`, für Sidecars `proxyv2`               | `global.hub`/`global.tag` gelten auch für injizierte Sidecars |
| `gateway` | `proxyv2`                                     | Chart setzt `image: auto`, der Injector setzt das Image ein   |
| `cni`     | `install-cni`                                 | eigenes `global.hub` im `cni`-Chart                           |
| `ztunnel` | `ztunnel`                                     | nur Ambient-Modus, Hub steht top-level als `hub`              |
| `ambient` | keins                                         | Umbrella-Chart, setzt `variant: distroless`                   |

Jedes Image gibt es zusätzlich als `<version>-distroless`. Der Chart `istiod-remote` endet mit
1.23.6, seitdem übernimmt `istiod` mit `profile=remote` diese Rolle.

## Umstellen

Hier stehen die einzelnen Befehle. Die Reihenfolge für einen laufenden Cluster, also ohne
Ausfall und mit Neustart der Sidecars, beschreibt [upgrade.md](upgrade.md).

### Helm-Repo

`helm repo add` lehnt eine neue URL für einen schon vorhandenen Namen ab. Deshalb `--force-update`:

```bash
helm repo add istio https://blob.istio.io/istio-release/charts --force-update
helm repo update istio
helm search repo istio/istiod --versions | head
```

Prüfen, worauf der Alias zeigt:

```bash
helm repo list | grep istio
```

### OCI statt Repo

Ohne `helm repo add`:

```bash
helm upgrade --install istiod oci://ghcr.io/istio/release/charts/istiod \
  --version 1.32.1 -n istio-system --wait
```

### Image-Hub fest setzen

Für 1.30.0 bis 1.30.8 Pflicht, sonst eine Absicherung gegen geänderte Defaults:

```bash
helm upgrade --install istio-cni istio/cni -n kube-system \
  --version 1.30.8 --reuse-values \
  --set global.hub=docker.io/istio

helm upgrade --install istiod istio/istiod -n istio-system \
  --version 1.30.8 --reuse-values \
  --set global.hub=docker.io/istio
```

Bei Ambient zusätzlich:

```bash
helm upgrade --install ztunnel istio/ztunnel -n istio-system \
  --version 1.30.8 --reuse-values \
  --set hub=docker.io/istio
```

Laufende Sidecars behalten ihr altes Image bis zum nächsten Pod-Neustart. Nach dem Upgrade von
`istiod` deshalb die Workloads neu starten:

```bash
kubectl rollout restart deployment -n <namespace>
```

Wer eine eigene Registry spiegelt, siehe
[`ovintegration/images/images.md`](../ovintegration/images/images.md). Die Quelle für den Spiegel
ist `docker.io/istio`.

### Weitere Stellen mit der alten URL

- `Chart.yaml` mit `dependencies[].repository`
- `--repo`-Parameter in Skripten und CI
- ArgoCD-`Application`s mit `spec.source.repoURL`
- Proxy-Repos in Artifactory oder Nexus, die auf `istio-release.storage.googleapis.com` zeigen
- Download-Skripte für `istioctl`, die nicht `https://istio.io/downloadIstio` verwenden (das
  Skript lädt von GitHub und ist nicht betroffen)

## Selbst nachprüfen

### Cluster: welche Pods nutzen noch alte Registries?

```bash
kubectl get pods -A \
  -o jsonpath='{range .items[*]}{.metadata.namespace}{"\t"}{.metadata.name}{"\t"}{range .spec.initContainers[*]}{.image}{" "}{end}{range .spec.containers[*]}{.image}{" "}{end}{"\n"}{end}' \
  | grep -E 'gcr\.io/istio-release|registry\.istio\.io'
```

Keine Ausgabe heißt: kein laufender Pod zieht noch aus den alten Registries.

### Cluster: welcher Hub ist in den Helm-Releases gesetzt?

```bash
helm get values istiod -n istio-system --all | grep -E '^\s*hub:'
helm get values istio-cni -n kube-system --all | grep -E '^\s*hub:'
```

### Repo: alte URL im Code suchen

```bash
grep -rnE 'istio-release\.storage\.googleapis\.com|gcr\.io/istio-release|registry\.istio\.io' .
```

### Chart: Default-Hub einer Version

```bash
helm show values istio/istiod --version 1.30.8 | grep -E '^    hub:'
```

Über alle Versionen eines Minor-Release:

```bash
for v in $(helm search repo istio/istiod --versions -o json | jq -r '.[].version' | grep '^1\.30\.'); do
  echo -n "$v: "
  helm show values istio/istiod --version "$v" | grep -E '^    hub:' | awk '{print $2}'
done
```

### Erreichbarkeit der Quellen

```bash
curl -sSL -o /dev/null -w '%{http_code} %{url_effective}\n' https://blob.istio.io/istio-release/charts/index.yaml
curl -sSL -o /dev/null -w '%{http_code}\n' https://istio-release.storage.googleapis.com/charts/index.yaml
helm show chart oci://ghcr.io/istio/release/charts/base --version 1.32.1
```

## Quellen

- [Istio-Blog: Retirement of GCP](https://istio.io/latest/blog/2026/retirement-of-gcp/):
  alte und neue Adressen, Termine der Abschaltung, betroffene Versionen, neuer Signaturschlüssel
- [Neues Helm-Repo, `index.yaml`](https://blob.istio.io/istio-release/charts/index.yaml):
  verfügbare Chart-Versionen und Veröffentlichungsdaten
- [OCI-Charts auf ghcr.io](https://github.com/orgs/istio/packages?repo_name=release):
  Charts unter `ghcr.io/istio/release/charts`
- [Istio-Images auf Docker Hub](https://hub.docker.com/u/istio): `pilot`, `proxyv2`,
  `install-cni`, `ztunnel` mit und ohne `-distroless`
- [kiali PR #10342](https://github.com/kiali/kiali/pull/10342): Umstellung der CI auf
  `blob.istio.io`
- [kubernaut PR #2656](https://github.com/jordigilh/kubernaut/pull/2656): Fehlerbild mit dem alten
  Repo und `helm repo add` bei geänderter URL
- [Artifact Hub Issue #4928](https://github.com/artifacthub/hub/issues/4928): Artifact Hub zeigt
  noch die alte Repo-URL an
