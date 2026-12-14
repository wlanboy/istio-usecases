# Kube-API-Zugriff im Multi-Cluster-Mesh: Abschätzung nach BSI IT-Grundschutz

Dieses Dokument schätzt ab, was nötig ist, damit ein Cluster im Multi-Cluster-Mesh die Kube-API
des anderen Clusters erreichen darf, und welche Maßnahmen der IT-Grundschutz dafür fordert. Es
baut auf [`ovintegration/primary.md`](../ovintegration/primary.md) (Multi-Primary) und
[`ovintegration/istio-multi-cloud.md`](../ovintegration/istio-multi-cloud.md)
(Architekturvergleich) auf.

Die Anforderungs-IDs beziehen sich auf das IT-Grundschutz-Kompendium, Edition 2023. Vor einer
Prüfung gegen die aktuell gültige Fassung abgleichen, falls im Haus schon nach Grundschutz++
gearbeitet wird.

## Ergebnis

- Das East-West-Gateway braucht selbst keinen Zugriff auf die Kube-API. Den Zugriff braucht
  `istiod` im jeweils anderen Cluster, und zwar über das Remote Secret.
- Aus BSI-Sicht ist das ein Zugriff von außen auf die Steuerungsebene eines Clusters. Die
  Steuerungsebene hat den höchsten Schutzbedarf im Cluster. Ein solcher Zugang muss begründet,
  netzseitig eng begrenzt, mit minimalen Rechten ausgestattet, protokolliert und im
  Berechtigungskonzept dokumentiert sein.
- Die Kube-API über das East-West-Gateway zu veröffentlichen (Variante B unten) vermischt
  Datenebene und Steuerungsebene. Das widerspricht APP.4.4.A7 (Separierung der Netze) und sollte
  nur mit dokumentierter Risikoakzeptanz gewählt werden.
- Wenn nur einzelne Services clusterübergreifend erreichbar sein müssen, ist Mesh Federation die
  BSI-freundlichere Wahl, weil dort kein Cluster die Kube-API des anderen erreicht.

## Wer greift auf welche Kube-API zu

| Topologie | Wer ruft die fremde Kube-API auf | Rechte | Rolle des East-West-Gateways |
|---|---|---|---|
| Multi-Primary | beide `istiod`, jeweils auf den anderen Cluster | List/Watch über `istio-reader-service-account` | nur Datenverkehr auf Port 15443, kein API-Zugriff |
| Primary-Remote | `istiod` im Primary auf den Remote-Cluster; der Remote-API-Server ruft außerdem die Webhooks von `istiod` auf | List/Watch auf dem Remote-Cluster, dazu Webhook-Aufrufe vom Remote-API-Server an `istiod` | 15443 für Daten, 15012 (xDS/CA) und 15017 (Webhooks) zur Primary-`istiod` |
| Mesh Federation | niemand | keine | Daten und Discovery per gRPC über das Federation-Gateway |

Im Primary-Remote-Fall läuft also Steuerungsverkehr schon in der Standardinstallation über das
East-West-Gateway: Der Remote-API-Server erreicht die Validierungs- und Injection-Webhooks über
Port 15017. Das ist der Fall, in dem das Gateway tatsächlich Teil des Steuerungspfads ist.

### Variante A: direkter Zugriff auf den API-Server

`istiod` verbindet sich mit der API-Server-Adresse aus dem Remote Secret, auf OpenShift
typischerweise `https://api.<cluster>.<domain>:6443`. Der API-Server-Endpunkt muss dafür vom
anderen Cluster aus erreichbar sein, über einen privaten Pfad (VPN, Interconnect, WireGuard).

### Variante B: Kube-API über das East-West-Gateway

Das East-West-Gateway bekommt einen zusätzlichen TLS-Passthrough-Server, der per SNI auf den
Service `kubernetes.default.svc` weiterleitet. Das Remote Secret zeigt dann auf die
Gateway-Adresse und setzt `tls-server-name: kubernetes.default.svc`, damit das Zertifikat des
API-Servers passt. Der API-Server muss so nicht separat veröffentlicht werden, dafür hängt die
Steuerungsebene an einem Gateway der Datenebene.

### Variante C: Federation

Kein Kube-API-Zugriff über Clustergrenzen. Siehe
[`ovintegration/federation.md`](../ovintegration/federation.md).

## Betroffene Bausteine

| Baustein | Anforderung | Bezug |
|---|---|---|
| APP.4.4 Kubernetes | A3 Identitäts- und Berechtigungsmanagement | jeder Zugriff auf die API authentifiziert und autorisiert, minimale Rechte |
| | A7 Separierung der Netze | Netze für Administration, Steuerungsebene und Anwendungen trennen |
| | A9 Nutzung von Service-Accounts | eigener Service-Account pro Zweck, Token nur wo nötig |
| | A10 Absicherung der Automatisierung | Remote Secret ist ein Zugang für automatisierte Prozesse |
| | A12 Absicherung der Infrastruktur-Anwendungen | `istiod` und Gateways gehören zur Infrastruktur |
| | A13 Automatisierte Auditierung der Konfiguration (erhöhter Schutzbedarf) | RBAC und Gateway-Konfiguration regelmäßig prüfen |
| | A18 Mikro-Segmentierung (erhöhter Schutzbedarf) | Zugriff nur von definierten Quellen |
| SYS.1.6 Containerisierung | Schutz der Container-Infrastruktur | Gateway-Pods gehärtet betreiben |
| NET.1.1 Netzarchitektur und -design | Zonenkonzept | Clusterverbindung als eigener Übergang zwischen Zonen |
| NET.3.3 VPN | Absicherung des Tunnels | wenn der Pfad über VPN oder WireGuard läuft |
| ORP.4 Identitäts- und Berechtigungsmanagement | Vergabe, Prüfung und Entzug von Rechten | Remote-Secret-Token als technische Kennung führen |
| CON.1 Kryptokonzept | Schlüssel- und Zertifikatsverwaltung | API-Server-CA, Mesh-Root-CA, Token |
| OPS.1.1.5 Protokollierung | Ereignisse aufzeichnen und auswerten | Audit-Log des API-Servers, Gateway-Access-Log |
| DER.1 Detektion | sicherheitsrelevante Ereignisse erkennen | Alarm bei ungewöhnlichen Zugriffen mit dem Reader-Token |
| DER.4 Notfallmanagement | Notfallvorsorge | Token sperren, Clusterkopplung trennen |

Die Kube-API gehört zur Steuerungsebene. Ein Zugang mit Leserechten zeigt die gesamte Topologie des
Clusters und je nach Rechten auch Secrets. Für die Schutzbedarfsfeststellung nach BSI 200-2
ist der Zugang deshalb mindestens mit "hoch" anzusetzen, das zieht die Anforderungen für
erhöhten Schutzbedarf (A13 bis A21) in den Prüfumfang.

## Maßnahmen

### Netz (APP.4.4.A7, A18, NET.1.1, NET.3.3)

- API-Server-Endpunkt nur über einen privaten Pfad erreichbar machen, nie über das offene
  Internet. Bei GKE: Private Endpoint oder `master-authorized-networks` auf die Quelladressen
  der OpenShift-Seite begrenzen. Bei OpenShift: Firewall vor `api.<cluster>:6443` auf die
  Egress-Adressen der GKE-Nodes oder das Tunnel-Subnetz begrenzen.
- Den ausgehenden Weg ebenso eng fassen. `istiod` darf nur die eine fremde API-Server-Adresse
  erreichen (NetworkPolicy oder `EgressFirewall` im Namespace `istio-system`).
- Im Netzplan einen eigenen Zonenübergang "Cluster A Steuerung ↔ Cluster B Steuerung"
  dokumentieren, getrennt vom Übergang für den Datenverkehr über Port 15443.
- Bei Variante B das East-West-Gateway für den API-Pfad als eigene Instanz betreiben (eigenes
  Deployment, eigener Service, eigene Quell-IP-Freigabe), nicht als zusätzlichen Port am
  Gateway für den Datenverkehr.
- Bei Primary-Remote die Ports 15012 und 15017 nur für die Quelladressen des Remote-Clusters
  öffnen. Bei Multi-Primary sind sie ungenutzt und sollten am Service entfernt oder an der
  Firewall gesperrt werden.

### Identität und Berechtigungen (APP.4.4.A3, A9, ORP.4)

- Die Rechte, die das Remote Secret mitbringt, vor der Inbetriebnahme prüfen und dokumentieren.
  `istioctl create-remote-secret` nutzt den `istio-reader-service-account` und dessen
  ClusterRole. Je nach Istio-Version enthält diese mehr als List/Watch auf Services, Endpoints,
  Pods und Nodes, zum Beispiel Lesezugriff auf Secrets oder `create` auf `tokenreviews` und
  `subjectaccessreviews`. Jede Berechtigung, die für den konkreten Anwendungsfall nicht
  gebraucht wird, ist zu begründen oder zu entfernen.
- Lesezugriff auf Secrets clusterweit ist der kritischste Punkt. Wenn er in der ClusterRole
  steht, prüfen, ob er für die gewählte Topologie nötig ist, und ihn sonst über eine eigene,
  schmalere ClusterRole ersetzen.
- `discoverySelectors` in `istiod` setzen, damit nur freigegebene Namespaces überhaupt
  verarbeitet werden. Das verringert die Daten, die über den Zugang fließen, ersetzt aber keine
  RBAC-Beschränkung: Die API liefert trotzdem alles, was die ClusterRole erlaubt.
- Den Reader-Service-Account im Berechtigungskonzept als technische Kennung mit Eigentümer,
  Zweck, Gegenstelle und Prüfintervall führen.
- Das East-West-Gateway selbst braucht keine Kube-API-Rechte. Für ein reines
  `AUTO_PASSTHROUGH`-Gateway ohne `credentialName` die Role im Helm-Chart abschalten
  (`--set rbac.enabled=false`) und prüfen, dass der Service-Account keine weiteren Bindings hat.

### Token-Lebenszyklus (APP.4.4.A9, CON.1)

- `create-remote-secret` erzeugt standardmäßig ein langlebiges Bearer-Token. Das ist ein
  statisches Zugangsdatum ohne Ablauf und wie ein Passwort einer technischen Kennung zu
  behandeln.
- Rotationsintervall festlegen und das Verfahren beschreiben: neues Token-Secret anlegen,
  Remote Secret neu erzeugen und auf der Gegenseite einspielen, altes Token-Secret löschen.
- Das Remote Secret liegt im fremden Cluster in `istio-system`. Zugriff auf Secrets in diesem
  Namespace dort auf die Plattform-Administration beschränken. Wer dort Secrets lesen kann, hat
  den Lesezugang zum anderen Cluster.
- Etcd-Verschlüsselung für Secrets in beiden Clustern aktivieren (APP.4.4.A20 bei erhöhtem
  Schutzbedarf).

### Kryptografie (CON.1)

- Das Remote Secret muss die CA des API-Servers enthalten und sie prüfen.
  `insecure-skip-tls-verify` ist nicht zulässig.
- Bei Variante B endet TLS nicht am Gateway (Passthrough), die Ende-zu-Ende-Prüfung zwischen
  `istiod` und API-Server bleibt erhalten. Das Gateway sieht nur die SNI. Eine Terminierung am
  Gateway mit neuem TLS zum API-Server wäre schwächer und ist zu vermeiden.
- Der Tunnel zwischen den Clustern (WireGuard, IPsec) ist ein eigenes Kryptoverfahren und gehört
  mit Algorithmen und Schlüsselwechsel ins Kryptokonzept.

### Protokollierung und Detektion (OPS.1.1.5, DER.1)

- Audit-Logging des API-Servers so konfigurieren, dass Zugriffe des Reader-Service-Accounts
  erfasst werden. OpenShift: Audit-Profil mindestens `Default`. GKE: Cloud Audit Logs für Admin
  Activity und Data Access.
- Alarm, wenn der Reader-Service-Account schreibende Verben nutzt, Secrets liest oder von einer
  anderen Quelladresse kommt als der freigegebenen.
- Bei Variante B das Access-Log des API-Gateways aktivieren und zentral sammeln.

### Betrieb und Notfall (APP.4.4.A10, A13, DER.4)

- Die RBAC-Definition des Reader-Service-Accounts und die Gateway-Konfiguration im Git führen
  und Abweichungen automatisch prüfen.
- Ein Notfallverfahren beschreiben: Remote Secret auf der Gegenseite löschen, Token-Secret im
  eigenen Cluster löschen, Firewall-Freigabe zurückziehen. Bei Multi-Primary läuft jeder Cluster
  danach allein weiter, bei Primary-Remote verliert der Remote-Cluster die Konfiguration.
- Istio-Updates auf beiden Seiten abstimmen, weil sich die ClusterRole des Readers zwischen
  Versionen ändern kann. Nach jedem Update die Rechteprüfung wiederholen.

## Bewertung der Varianten

| | A: direkter API-Zugriff | B: API über East-West-Gateway | C: Federation |
|---|---|---|---|
| Kube-API von außen erreichbar | ja, über privaten Pfad | ja, über das Gateway | nein |
| Trennung Steuerung/Daten (A7) | erfüllbar | verletzt, wenn dieselbe Gateway-Instanz genutzt wird; mit eigener Instanz eingeschränkt | erfüllt |
| zusätzliche Angriffsfläche | API-Server-Endpunkt | Gateway-Pod als Weg in die Steuerungsebene | nur exportierte Services |
| Aufwand Nachweis | mittel | hoch, Risikoakzeptanz nötig | gering |

Empfehlung: Variante C, wenn nur ausgewählte Dienste geteilt werden. Wenn Multi-Primary wegen
automatischem Failover nötig ist, Variante A mit privatem Pfad und eingeschränkter ClusterRole.
Variante B nur, wenn der API-Server technisch nicht separat erreichbar gemacht werden kann, und
dann mit eigener Gateway-Instanz und dokumentierter Risikoakzeptanz.

## Restrisiken für die Risikoanalyse (BSI 200-3)

- Wird der fremde Cluster kompromittiert, erhält der Angreifer das Remote Secret und damit
  Lesezugriff auf die eigene Kube-API im Umfang der ClusterRole.
- Rechteausweitung durch Istio-Updates, die die Reader-ClusterRole erweitern.
- Bei Multi-Primary gelten kompromittierte Workload-Identitäten mesh-weit, weil beide Cluster
  derselben Root-CA vertrauen.
- Bei Variante B: Schwachstelle im Envoy des Gateways öffnet einen Netzweg zum API-Server.

## Prüfbefehle

Rechte des Reader-Service-Accounts anzeigen:

```bash
kubectl get clusterrolebinding -o wide | grep istio-reader
kubectl get clusterrole -o name | grep istio-reader
kubectl get clusterrole <name-aus-vorherigem-befehl> -o yaml
```

Prüfen, was der Service-Account konkret darf:

```bash
kubectl auth can-i --list \
  --as=system:serviceaccount:istio-system:istio-reader-service-account
kubectl auth can-i get secrets -A \
  --as=system:serviceaccount:istio-system:istio-reader-service-account
kubectl auth can-i create pods -A \
  --as=system:serviceaccount:istio-system:istio-reader-service-account
```

Rechte des East-West-Gateway-Service-Accounts prüfen (sollte keine sein):

```bash
kubectl auth can-i --list \
  --as=system:serviceaccount:istio-system:istio-eastwestgateway
kubectl -n istio-system get rolebinding,role -o wide | grep eastwest
```

Remote Secrets im Cluster auflisten und auf `insecure-skip-tls-verify` prüfen:

```bash
kubectl -n istio-system get secret -l istio/multiCluster=true
kubectl -n istio-system get secret <remote-secret> -o jsonpath='{.data.*}' \
  | base64 -d | grep -E 'server:|insecure-skip-tls-verify|tls-server-name'
```

Offene Ports am East-West-Gateway:

```bash
kubectl -n istio-system get svc istio-eastwestgateway \
  -o jsonpath='{range .spec.ports[*]}{.name}{"\t"}{.port}{"\n"}{end}'
```
