# Wann man Istio NICHT einsetzen sollte

Dieses Repo zeigt anhand von Usecases, wofür sich Istio gut eignet. Genauso wichtig ist die Gegenfrage, wann
sich der Aufwand nicht lohnt. Dieses Dokument sammelt Argumente, warum Istio in bestimmten Situationen die
falsche Wahl ist, und belegt sie mit Quellen.

Stand: 13.12.2026, geprüft gegen Istio 1.32.1, Kubernetes 1.37, Cilium 1.20.5, Linkerd edge-26.12.3. Die
Nummern in eckigen Klammern verweisen auf die [Quellenliste](#quellen) am Ende.

## 1. Zu wenige Services oder ein zu kleines Platform-Team

Ein Service Mesh zahlt sich erst aus, wenn es viele Services und mehrere Teams gibt, die sich nicht mehr auf
Zuruf abstimmen können.

- Eine belastbare Schwelle nennt keine Primärquelle, weder die Istio-Doku noch CNCF, ThoughtWorks oder
  Buoyant. Zahlen wie „ab 20“ oder „ab 50 Services“ stammen aus Blogs. Als Erfahrungswert dieses Repos gilt
  trotzdem: Unter etwa 30 bis 50 Services und mit einem Platform-Team aus ein oder zwei Personen lohnt sich
  der Betrieb meist nicht. Timeouts und Retries lassen sich dann noch im Anwendungscode oder in einer
  gemeinsamen Bibliothek durchsetzen.
- ThoughtWorks hatte Istio im Mai 2020 auf „Adopt“ gesetzt, mit dem Zusatz „not for the fainthearted“ [1].
  Seitdem steht Istio nicht mehr auf dem Radar. Der Eintrag „Service mesh without sidecar“ (November 2025,
  „Assess“) berichtet von guten Erfahrungen mit Ambient Mode, allerdings nur „in small-scale clusters“ [2].
- Dieses Repo nutzt eine eigene Heuristik, die aus keiner Quelle stammt. Ein Mesh kommt in Frage, wenn
  mindestens zwei der drei Fragen mit „Ja“ beantwortet werden.
  1. Schreibt eine Regulierung oder ein Security-Review mTLS zwischen Services vor, statt es nur zu
     wünschen?
  2. Gibt es 50 oder mehr Services über mehrere Teams, die eine einheitliche Policy brauchen, ohne dass man
     sich auf die Implementierung im Code jedes Teams verlassen kann?
  3. Braucht ihr clusterübergreifendes, identitätsbasiertes Routing, das ein regionales Gateway mit
     Service-Registry nicht mehr leisten kann?

### Observability allein reicht als Grund nicht

Istio erzeugt Spans am Proxy, verknüpft sie aber nicht von selbst zu einem Trace. Die Doku sagt dazu
wörtlich: „each application must collect headers from each incoming request and forward the headers to all
outgoing requests“ [3]. Gemeint sind unter anderem `x-request-id`, `traceparent` und `tracestate`. Den
Anwendungscode muss man also ohnehin ändern. Dabei lässt sich gleich OpenTelemetry einbauen. Das liefert
auch anwendungsbezogene Attribute wie User oder Mandant, die der Proxy nicht kennt. Im Ambient Mode
liefert ztunnel nur L4-Telemetrie. L7-Metriken gibt es erst mit einem Waypoint-Proxy [4].

## 2. Monolithen und VM-artige Workloads in Containern

Wurden Workloads containerisiert, ohne sie in feingranulare Services aufzuteilen (der Container ersetzt dann
nur die VM), gibt es kaum Service-zu-Service-Traffic, den ein Mesh steuern könnte. Ingress-Controller oder
Gateway API von Kubernetes bzw. OpenShift reichen dann aus.

## 3. Latenz und Ressourcen

Jeder Sidecar-Hop verlängert den Weg (Client, Sidecar, Sidecar, Server statt direkt). Die offizielle
Performance-Seite von Istio misst mit Istio 1.24, obwohl die Doku inzwischen zu 1.32 gehört [5]. Bei 1000
Requests pro Sekunde mit 1 KB Payload, mTLS und zwei Worker-Threads gibt sie an:

| Komponente | CPU | Speicher |
|---|---|---|
| Sidecar | ca. 0,20 vCPU | ca. 60 MB |
| Waypoint (Ambient, L7) | ca. 0,25 vCPU | ca. 60 MB |
| ztunnel (Ambient, L4, pro Node) | ca. 0,06 vCPU | ca. 12 MB |

Die Latenz zeigt die aktuelle Seite nur als Diagramm (P90/P99). Die letzte Fassung mit Zahlen im Text (Doku
1.22, gemessen mit Istio 1.21) nannte für Client- und Server-Proxy zusammen etwa 0,182 ms (P90) und 0,248 ms
(P99) zusätzlich. Die Zahl „2 bis 10 ms pro Hop“, die in vielen Blogs steht, lässt sich aus der Istio-Doku
nicht belegen. In tiefen Call-Chains und mit L7-Features wie Retries, Fault Injection oder Wasm-Filtern
steigt der Wert. Für Hochfrequenz-Trading, Medien-Streaming oder Echtzeit-Spiele muss man deshalb mit der
eigenen Last messen, statt sich auf Herstellerzahlen zu verlassen. Die Doku schreibt selbst „Different
hardware will give different values“ [5].

Beim Ressourcenbedarf sind zwei Punkte wichtig:

- Die CPU skaliert mit der Last. Einen festen Wert pro Pod gibt es nicht. Das Helm-Chart reserviert pro
  Sidecar standardmäßig `cpu: 100m` und `memory: 128Mi` als Request (Limits `2000m` und `1024Mi`) [6]. Bei
  hunderten Pods blockieren diese Requests Kapazität im Scheduler, auch wenn der Proxy kaum Traffic verarbeitet.
- Der Speicher wächst mit der Konfiguration. Ohne Einschränkung bekommt jeder Proxy die Konfiguration aller
  Namespaces. Die Doku nennt es „critical to limit the configuration scope“ und verweist auf die
  `Sidecar`-Ressource, `exportTo` und `discoverySelectors` [7]. Diese Pflege kommt als Daueraufgabe dazu.

## 4. Operative Komplexität und Lebenszyklus

- Istio erscheint etwa einmal pro Quartal in einer neuen Minor-Version. Jede Version bekommt Support „until
  6 weeks after the N+2 minor release“, also etwa sieben bis acht Monate [8]. Am 13.12.2026 sind 1.30, 1.31
  und 1.32 unterstützt. Für 1.30 erwartet das Projekt das Support-Ende am 16.12.2026. Wer ein Mesh betreibt,
  plant also mindestens zwei Upgrades im Jahr ein.
- In-Place-Upgrades gehen nur eine Minor-Version weiter. Ein Canary-Upgrade über Revisionen darf zwei
  Minor-Versionen überspringen [9]. Die Control Plane darf der Data Plane eine Version voraus sein, aber nie
  hinterher [8].
- Die Upgrade-Notes enthalten regelmäßig Änderungen am Verhalten. Istio 1.30 verlangt zum Beispiel
  Gateway-API-CRDs in Version `v1.5.x` und Authentifizierung für die XDS-Debug-Endpoints [10].
- Für die Fehlersuche braucht das Team Envoy-Wissen, etwa zu Response-Flags wie `UC` oder `NR`,
  zu `istioctl proxy-config` und zur Syntax von `EnvoyFilter`. Mit Linux-Bordmitteln wie `tcpdump` kommt man im
  Mesh nicht weit, weil der Traffic zwischen den Proxies verschlüsselt ist.
- istiod wird zu einer kritischen Komponente für Deployments. Der Validation-Webhook arbeitet „fail-close“.
  Ist istiod nicht erreichbar, lässt sich keine Istio-Konfiguration anlegen [11]. Der Injection-Webhook
  steht im Helm-Chart auf `failurePolicy: Fail` [12]. Neue Pods in injizierten Namespaces starten dann
  nicht.

Ohne ein Platform-Team, das dieses Wissen aufbaut und hält, wird jede Störung zur Blackbox.

## 5. Workloads und Protokolle, die nicht ins Mesh passen

Die Istio-Doku listet mehrere Fälle, in denen das Mesh nicht oder nur mit Zusatzkonfiguration funktioniert.

- **UDP und andere Nicht-TCP-Protokolle.** „Non-TCP based protocols, such as UDP, are not proxied“ [13].
  Dieser Traffic läuft ohne mTLS, Policy und Telemetrie am Mesh vorbei. Ingress- und Egress-Gateways können
  ihn nicht weiterleiten.
- **Server-first-Protokolle** wie MySQL vertragen die automatische Protokollerkennung nicht [13]. Die Ports
  25, 53, 3306 und 27017 behandelt Istio automatisch als TCP. Für andere Ports muss das Protokoll explizit
  deklariert werden [14]. Im Ambient Mode entfällt dieser Schritt [4].
- **Direkte Pod-IP-Zugriffe** (Headless Services, StatefulSets, Clustering-Protokolle wie bei Kafka,
  Elasticsearch oder Cassandra) treffen kein Istio-Routing. Typisch ist dann ein `503` mit Flag `UC` [15].
- **HTTP/1.0** unterstützt Envoy upstream nicht [15].
- **Langlebige Verbindungen** wie WebSockets oder gRPC-Streams leiden unter Konfigurationsänderungen.
  Ändert sich zum Beispiel eine AuthorizationPolicy, leert Envoy die betroffenen Listener und schließt nach
  `drainDuration` die verbliebenen Verbindungen fast gleichzeitig. Ein Issue beschreibt den Reconnect-Sturm,
  der darauf folgt. Das Projekt hat es im Mai 2026 automatisch geschlossen, ohne es zu beheben [16].
- **Startreihenfolge.** `holdApplicationUntilProxyStarts` steht standardmäßig auf `false`. Apps, die beim
  Start Netz brauchen, können „hang or restart“ [17]. Init-Container laufen vor dem Proxy und haben im
  Sidecar-Modus mit Istio CNI kein Netz. Die Doku nennt als Umgehung `runAsUser: 1337` oder
  Ausnahmen per `traffic.sidecar.istio.io/excludeOutboundIPRanges` [18].
- **Jobs und CronJobs** hingen früher, weil der Sidecar nie beendet wurde. Native Sidecars (in Kubernetes
  seit 1.33 stabil [19]) lösen das. Istio aktiviert sie über `ENABLE_NATIVE_SIDECARS=auto`. Laut einem
  Maintainer greift das nur, wenn alle Nodes mindestens Kubernetes 1.33 haben [20]. Die Upgrade-Notes zu 1.27
  warnen, dass `istio-proxy` damit zum Init-Container wird und andere Mutating Webhooks oder Controller
  brechen können [21].
- **Ohne Istio CNI** braucht `istio-init` die Capabilities `NET_ADMIN` und `NET_RAW`. Der Namespace muss dann
  das Pod-Security-Level `privileged` haben, `baseline` und `restricted` blockieren den Pod [14].

## 6. Plattformen mit Einschränkungen

- **EKS Fargate** erlaubt keine DaemonSets und keine privilegierten Container [22]. Damit fallen sowohl
  `istio-init` als auch Istio CNI weg, und Ambient Mode (ztunnel ist ein DaemonSet) ebenso.
- **GKE Autopilot.** Der Istio-CNI-Node-Agent braucht `SYS_ADMIN` und läuft dort nicht. Istio verweist auf
  `istio-init` [23]. Weil Ambient Mode Istio CNI voraussetzt, kommt er auf Autopilot vermutlich nicht in
  Frage. Eine Quelle, die das ausdrücklich sagt, haben wir nicht gefunden.
- **OpenShift.** Red Hat unterstützt Istio nur über OpenShift Service Mesh 3 (Sail Operator). Version 3.3.10
  liefert Istio 1.28.10 aus, eine Linie, die upstream seit 01.07.2026 kein Support mehr hat [24]. Patches
  kommen damit im Rhythmus von Red Hat, nicht von upstream. `EnvoyFilter` ist dort nur Developer Preview,
  Ambient-Multicluster und Dual-Stack in Ambient sind Technology Preview [24]. Details zur Installation
  stehen in [ovintegration/](ovintegration/).
- **Ambient Mode mit Cilium als CNI** braucht `cni.exclusive=false`, und `bpf.masquerade=true` „is not
  currently supported“ [25]. Auf EKS gibt es Probleme mit Pod-Security-Groups im Strict-Modus, auf GKE muss
  eine ResourceQuota für `node-critical` existieren [25].
- **Dual-Stack/IPv6** ist für Sidecar und Ambient im Status Beta [26].

## 7. Sicherheit: mehr Angriffsfläche und überraschende Defaults

Ein Mesh soll die Sicherheit erhöhen, bringt aber eigenen Code in jeden Request-Pfad.

- Istio hat 2026 bis zum 02.12. zehn Security Bulletins veröffentlicht (2023 fünf, 2024 sieben, 2025 drei)
  [27]. Das Bulletin ISTIO-SECURITY-2026-010 beschreibt unter anderem einen Absturz von istiod durch
  Anfragen ohne Credentials auf Port 15010 und einen Fall, in dem ztunnel Felder einer AuthorizationPolicy
  nicht durchsetzt [28]. Wer ein Mesh betreibt, braucht ein Patch-Budget für Istio und Envoy.
- Ohne AuthorizationPolicy erlaubt Istio jeden Request [29]. Das Mesh verschlüsselt also, schränkt aber
  nichts ein, bis jemand Policies schreibt.
- **Ambient Mode ohne Waypoint.** ztunnel überspringt L7-Regeln in einer AuthorizationPolicy. Eine
  ALLOW-Policy mit L7-Attributen (z. B. `methods: ["GET"]`) blockiert dadurch allen Traffic. Eine
  DENY-Policy, die nur L7-Attribute enthält, „does not block any traffic“ [29]. Eine Policy, die mit
  `notRequestPrincipals: ["*"]` eine Authentifizierung erzwingen soll, wirkt ohne Waypoint also nicht.
- Bei `ext_authz` steht `failOpen` auf `false` und `statusOnError` auf `403` [17]. Fällt der externe
  Autorisierungsdienst aus, scheitern alle betroffenen Requests.

## 8. Kosten, die man nicht sofort sieht

- **Metriken.** Istios Standardmetriken tragen viele Labels pro Quelle und Ziel. Für Produktion empfiehlt
  die Doku eine hierarchische Prometheus-Federation mit Recording Rules, um die Kardinalität zu senken [30].
  Ohne diese Arbeit wächst der Speicherbedarf von Prometheus mit jedem Service-Paar.
- **Traffic zwischen Zonen.** Cloud-Provider berechnen Traffic zwischen Availability Zones. Istio bevorzugt
  die eigene Zone erst, wenn neben `localityLbSetting` auch `outlierDetection` in einer DestinationRule
  gesetzt ist [31].
- **Reservierte Kapazität.** Die Default-Requests der Sidecars (siehe Abschnitt 3) belegen bei vielen Pods
  ganze Nodes.

## 9. Speziellere Alternativen

- **Verschlüsselung auf Node-Ebene.** Cilium verschlüsselt mit WireGuard oder IPsec den Traffic zwischen
  Nodes. Jeder Node bekommt dabei ein eigenes Schlüsselpaar, Traffic auf demselben Node bleibt
  unverschlüsselt [32]. Das ist kein mTLS mit Workload-Identität. Ciliums „Mutual Authentication“ ist auch in
  1.20 noch Beta, die Doku schreibt „This feature is still incomplete“ [33]. Reicht „verschlüsselt auf der
  Leitung“, genügt WireGuard. Verlangt die Prüfung Identität pro Workload, reicht es nicht.
- **Observability.** OpenTelemetry im Code liefert anwendungsbezogene Daten (siehe Abschnitt 1).
- **Traffic-Splitting und Canary am Rand.** Gateway API (aktuell v1.7.0 [34]) kann Gewichte pro Backend in
  einer `HTTPRoute` setzen, ganz ohne Mesh. Istio lässt sich auch nur als Ingress-Gateway betreiben. Die
  Zielservices dürfen laut Doku „inside or outside of the Istio mesh“ liegen [35].
- **Linkerd** braucht weniger Konfiguration und weniger Ressourcen. Ein Benchmark des Herstellers von 2021
  (Linkerd 2.10.2 gegen Istio 1.10.0, 2000 rps) maß 17,8 MB gegen 154,6 MB Proxy-Speicher [36]. Die Zahlen
  sind alt und berücksichtigen Ambient nicht. Bei der Lizenz ist Vorsicht nötig. Der Code bleibt Apache 2.0,
  aber seit Linkerd 2.15 (Februar 2024) gibt es stabile Releases nur über Buoyant Enterprise. Firmen ab 50
  Mitarbeitern müssen dafür seit 21.05.2024 zahlen [37]. Die wöchentlichen Edge-Releases gelten laut Projekt
  als „generally considered production ready“ [38].
- **Sidecarless.** Istio Ambient Mode oder Cilium Service Mesh bieten mTLS und L4/L7-Policies mit weniger
  Overhead pro Pod. Das hilft, wenn der Ressourcenverbrauch das Problem ist, nicht der Funktionsumfang.

## 10. Ambient Mode löst nicht alles

Ambient ist laut Istio „production-ready for single cluster use cases“ [4]. Es fehlen aber Funktionen, die
Sidecar-Installationen oft nutzen:

- `EnvoyFilter` wird nicht unterstützt, VMs ebenfalls nicht [4][26].
- In Waypoints sind `VirtualService`, `WasmPlugin`, `TLSRoute` und `TCPRoute` Alpha [26].
- Multicluster mit mehreren Netzen ist seit 1.29 Beta [39]. Die Doku rät: Wer Sidecars in Produktion
  betreibt, soll Ambient-Multicluster nicht aktivieren („we do not recommend enabling ambient
  multicluster“) [40]. Die Übersichtsseite [4] nennt Multicluster noch „not yet implemented“ und ist an
  dieser Stelle veraltet.
- L7-Policies und L7-Telemetrie gibt es nur mit Waypoint. Jeder Waypoint kostet wieder etwa so viel wie ein
  Sidecar (siehe Abschnitt 3).

## 11. Erfahrungsberichte

Öffentliche Post-Mortems großer Firmen, die Istio wieder entfernt haben, haben wir für 2023 bis 2026 nicht
gefunden. Bekannt ist ein Vortrag der New York Times auf dem Cilium + eBPF Day der KubeCon EU 2024
(„Transitioning from Istio to Cilium at the New York Times“) [41]. Ein Jahr später sprach die NYT auf der
KubeCon EU 2025 über Sidecar-loses Mesh mit Istio Ambient. Diese Angaben stammen aus Konferenz-Recaps, die
Aufzeichnungen haben wir nicht geprüft.

## Entscheidungshilfe

| Situation | Empfehlung |
|---|---|
| Unter 30 Services, kleines Platform-Team, kein mTLS-Zwang | Kein Mesh. OpenTelemetry, Ingress oder Gateway API und cert-manager reichen. |
| 30 bis 100 Services, eigenes Platform-Team, eine der drei Fragen mit „Ja“ | Leichteres Setup prüfen: Istio Ambient ohne Waypoints oder Linkerd (Lizenz beachten). |
| 100+ Services, mehrere Cluster, mindestens zwei Fragen mit „Ja“ | Istio, Aufwand für Upgrades und Policies bewusst einplanen. |
| Cilium ist bereits CNI, gefordert ist nur Verschlüsselung | WireGuard in Cilium. Für Workload-Identität reicht es nicht. |
| Monolith oder grob geschnittene Services | Kein Mesh, Ingress oder Gateway API reichen. |
| Latenzkritische Workloads | Overhead mit eigener Last messen, Ambient (nur ztunnel) bevorzugen. |
| Viel UDP, Server-first-Protokolle, Pod-IP-Clustering | Diese Workloads aus dem Mesh lassen oder Ambient prüfen. |
| EKS Fargate, GKE Autopilot | Sidecar-Mesh und Ambient scheiden praktisch aus. |
| OpenShift | Nur über OpenShift Service Mesh 3, Versionsabstand zu upstream einplanen. |

## Quellen

Alle Quellen abgerufen am 13.12.2026.

1. [ThoughtWorks Technology Radar: Istio](https://www.thoughtworks.com/radar/platforms/istio)
2. [ThoughtWorks Technology Radar: Service mesh without sidecar](https://www.thoughtworks.com/radar/techniques/service-mesh-without-sidecar)
3. [Istio: Distributed Tracing Overview, Trace Context Propagation](https://istio.io/latest/docs/tasks/observability/distributed-tracing/overview/#building-applications-to-support-trace-context-propagation)
4. [Istio: Sidecar or ambient?](https://istio.io/latest/docs/overview/dataplane-modes/)
5. [Istio: Performance and Scalability](https://istio.io/latest/docs/ops/deployment/performance-and-scalability/)
6. [istio/istio 1.32.1: istio-discovery values.yaml](https://github.com/istio/istio/blob/1.32.1/manifests/charts/istio-control/istio-discovery/values.yaml)
7. [Istio: Configuration Scoping](https://istio.io/latest/docs/ops/configuration/mesh/configuration-scoping/)
8. [Istio: Supported Releases](https://istio.io/latest/docs/releases/supported-releases/)
9. [Istio: Canary Upgrades](https://istio.io/latest/docs/setup/upgrade/canary/)
10. [Istio 1.30 Upgrade Notes](https://istio.io/latest/news/releases/1.30.x/announcing-1.30/upgrade-notes/)
11. [Istio: Configuration Validation Problems](https://istio.io/latest/docs/ops/common-problems/validation/)
12. [istio/istio release-1.32: mutatingwebhook.yaml](https://github.com/istio/istio/blob/release-1.32/manifests/charts/istio-control/istio-discovery/templates/mutatingwebhook.yaml)
13. [Istio: Protocol Selection](https://istio.io/latest/docs/ops/configuration/traffic-management/protocol-selection/)
14. [Istio: Application Requirements](https://istio.io/latest/docs/ops/deployment/application-requirements/)
15. [Istio: Traffic Management Problems](https://istio.io/latest/docs/ops/common-problems/network-issues/)
16. [istio/istio Issue #58100](https://github.com/istio/istio/issues/58100)
17. [Istio: MeshConfig Reference](https://istio.io/latest/docs/reference/config/istio.mesh.v1alpha1/)
18. [Istio: Install Istio with the Istio CNI node agent](https://istio.io/latest/docs/setup/additional-setup/cni/)
19. [Kubernetes: Sidecar Containers](https://kubernetes.io/docs/concepts/workloads/pods/sidecar-containers/)
20. [istio/istio Issue #57587](https://github.com/istio/istio/issues/57587)
21. [Istio 1.27 Upgrade Notes](https://istio.io/latest/news/releases/1.27.x/announcing-1.27/upgrade-notes/)
22. [Amazon EKS: AWS Fargate](https://docs.aws.amazon.com/eks/latest/userguide/fargate.html)
23. [Istio: Google Kubernetes Engine Platform Setup](https://istio.io/latest/docs/setup/platform-setup/gke/)
24. [Red Hat OpenShift Service Mesh 3.3 Release Notes (PDF)](https://docs.redhat.com/en/documentation/red_hat_openshift_service_mesh/3.3/pdf/release_notes/Red_Hat_OpenShift_Service_Mesh-3.3-Release_Notes-en-US.pdf)
25. [Istio: Ambient Platform-Specific Prerequisites](https://istio.io/latest/docs/ambient/install/platform-prerequisites/)
26. [Istio: Feature Status](https://istio.io/latest/docs/releases/feature-stages/)
27. [Istio: Security Bulletins](https://istio.io/latest/news/security/)
28. [ISTIO-SECURITY-2026-010](https://istio.io/latest/news/security/istio-security-2026-010/)
29. [Istio: Use Layer 4 security policy (Ambient)](https://istio.io/latest/docs/ambient/usage/l4-policy/)
30. [Istio: Observability Best Practices](https://istio.io/latest/docs/ops/best-practices/observability/)
31. [Istio: Locality Load Balancing](https://istio.io/latest/docs/tasks/traffic-management/locality-load-balancing/)
32. [Cilium: WireGuard Transparent Encryption](https://docs.cilium.io/en/stable/security/network/encryption-wireguard/)
33. [Cilium: Mutual Authentication (Beta)](https://docs.cilium.io/en/stable/network/servicemesh/mutual-authentication/mutual-authentication/)
34. [Gateway API Releases](https://github.com/kubernetes-sigs/gateway-api/releases)
35. [Istio: Ingress Gateways](https://istio.io/latest/docs/tasks/traffic-management/ingress/ingress-control/)
36. [Linkerd: Linkerd vs Istio benchmarks (2021)](https://linkerd.io/2021/05/27/linkerd-vs-istio-benchmarks/)
37. [Buoyant: Announcing Linkerd 2.15](https://www.buoyant.io/blog/announcing-linkerd-2-15-vm-workloads-spiffe-identities)
38. [Linkerd: Releases](https://linkerd.io/releases/)
39. [Istio 1.29 Release Announcement](https://istio.io/latest/news/releases/1.29.x/announcing-1.29/)
40. [Istio: Ambient Multicluster](https://istio.io/latest/docs/ambient/install/multicluster/)
41. [Isovalent: KubeCon Europe 2024 Wrap-up](https://isovalent.com/blog/post/kubecon-europe-2024-wrap-up/)
