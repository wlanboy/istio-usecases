# East-West-Gateway

Ein East-West-Gateway verbindet die Meshes zweier Cluster, die in unterschiedlichen Netzen
laufen. Die Installation für OpenShift und GKE steht in
[`ovintegration/primary.md`](../ovintegration/primary.md), Schritt 3.

Dieser Ordner sammelt Themen rund um das East-West-Gateway, die über die Installation
hinausgehen:

- [`kube-api-abschaetzung.md`](kube-api-abschaetzung.md): Welcher Cluster bei Multi-Primary,
  Primary-Remote und Federation die Kube-API des anderen erreichen muss, welche Rolle das
  East-West-Gateway dabei spielt und welche Maßnahmen der BSI IT-Grundschutz dafür fordert.
  Enthält Prüfbefehle für die Rechte des Reader-Service-Accounts und des Gateways.
