# Netzplan für das CraftOS-Internet (Empfehlung)

Das ist eine **Empfehlung**, kein Zwang – der Stack funktioniert mit jedem
Adressplan. Wer sich daran hält, kann sein Netz ohne Absprache an andere
anschließen.

Aufgebaut wie das echte Internet: **Provider** betreiben Core-Router und
verbinden sich an einem **Internet-Knoten** (wie DE-CIX). **Basen** sind
Kunden: ihr Basis-Router hängt über ein eigenes **Transfernetz** an einem
Core. Jede Basis hat ihre eigenen **Adressen** und eine eigene **AS-Nummer**,
die Wege lernen alle Router automatisch (`bgp.lua`).

```
                Internet-Knoten (Peering-LAN, Ender-Modems)
                100.100.0.0/24
        ┌──────────────┬──────────────┬──────────────┐
     Core 1         Core 2         Core 3         Dienste-Core
  100.100.0.1    100.100.0.2    100.100.0.3     100.100.0.10
     │   │             │                              │
 Transfer│Transfer   Transfer                     Transfer
 100.64.1.0/30  100.64.2.0/30  100.64.3.0/30     100.64.0.0/30
     │   │             │                              │
  Basis 1  Basis 2    Basis 3                     Basis 0: Dienste
 10.1.0.0/16 10.2.0.0/16 10.3.0.0/16             10.0.0.0/16 (Root-DNS ...)
```

## Adressbereiche

| Zweck | Bereich | Je Einheit | Vorbild im echten Internet |
|---|---|---|---|
| **Core ↔ Core** (Peering-LAN am Internet-Knoten) | `100.100.0.0/24` | eine Adresse je Core-Router (`.1`–`.254`) | gemeinsames Peering-LAN eines Internet-Knotens (DE-CIX, AMS-IX) |
| **Core ↔ Basis** (Transfernetze) | `100.64.0.0/16` | ein `/30` je Verbindung: `100.64.N.0/30`, Core `.1`, Basis `.2` | Transfernetze zwischen Provider und Kunde |
| **Zweitanbindung** einer Basis an einen weiteren Core | `100.65.0.0/16` | `100.65.N.0/30`, wie oben | zweiter Provider / Redundanz (Multihoming) |
| **Basen** (Kundennetze) | `10.0.0.0/8` | ein `/16` je Basis: `10.N.0.0/16` | Präfix des Kunden, vom Provider bzw. der Registry vergeben |
| **Dienste** (Root-DNS, Git-Spiegel ...) | `10.0.0.0/16` | „Basis 0“ | Root-Server und zentrale Infrastruktur |
| **Test** | `10.255.0.0/16` | – | Labornetze, nie im Peering ankündigen |

`N` = Nummer der Basis (1–254). Alles liegt in Bereichen, die im echten
Internet nicht öffentlich geroutet werden: `100.64.0.0/10` ist der „Shared
Address Space“ für Provider-Netze (RFC 6598), `10.0.0.0/8` privater Bereich
(RFC 1918). Im echten Internet hätten Kunden öffentliche Präfixe – unser
Netz ist geschlossen, deshalb private.

Transfernetze sind `/30` (vier Adressen: Netz, Core, Basis, Broadcast). Ein
`/31` wie bei manchen Providern geht mit dem Stack nicht.

## Aufteilung innerhalb einer Basis (`10.N.0.0/16`)

| Netz | Zweck | Adressen |
|---|---|---|
| `10.N.0.0/24` | Haus-Netz (Kabelmodems) | Router `.1`, DHCP-Server `.3`, DNS (falls eigener) `.53`, feste Geräte `.10`–`.99`, DHCP-Bereich `.100`–`.199` |
| `10.N.1.0/24` | Server, von außen erreichbar (DMZ) | Webserver, Mailserver ab `.10` |
| `10.N.2.0/24` | Turtles und Automatisierung | |
| `10.N.3.0/24` – `10.N.255.0/24` | frei | |

Ein Basis-Router meldet das ganze `/16` bzw. seine angeschlossenen Netze.

## AS-Nummern

Private AS-Nummern wie im echten Internet (RFC 6996, `64512`–`65534`):

| Wer | AS |
|---|---|
| Core-Router / Provider | `64512` + Nummer des Cores (Core 1 = `64513`) |
| Dienste (Basis 0) | `65000` |
| Basis N | `65000` + N (Basis 1 = `65001`) |

Jeder Router braucht eine **eigene** AS-Nummer (siehe `bgp.lua`).

## Zentrale Dienste (Basis 0)

| Dienst | Adresse | Name |
|---|---|---|
| Root-DNS | `10.0.0.53` | – (bei allen Computern als DNS eintragen) |
| Git-Spiegel (`gitspiegel.lua`) | `10.0.0.80` | `git.mc` |

Namen enden auf **`.mc`** (z. B. `shop.mc`, `post.mc`). Server tragen sich
beim Root-DNS selbst ein.

## Beispiel: Basis 3 an Core 2

**Core 2** (normaler Computer, zwei Ender-Modems):

| Modem | Adressen |
|---|---|
| Ender 1 | `100.100.0.2/24` (Peering) |
| Ender 2 | `100.64.3.1/30` (Transfer zu Basis 3) |

Je Transfernetz ein eigenes Ender-Modem (ein Modem = eine Adresse). Ein
Computer hat sechs Seiten: ein Peering-Modem und bis zu fünf Basen je Core.
Für mehr Basen einen weiteren Core aufstellen.

AS `64514`, automatisches Routing an, Firewall: Routing (UDP/TCP 179) und
ICMP erlauben, alles andere durchleiten.

**Basis-Router 3:**

| Modem | Adressen |
|---|---|
| Ender | `100.64.3.2/30` (Transfer) |
| Kabel | `10.3.0.1/24` (Haus-Netz) |

AS `65003`, automatisches Routing an, Gateway leer, DNS `10.0.0.53`,
Firewall mit Grundschutz. Alles lässt sich mit `netzassistent` (Rolle
Router) eingeben.

Einfachere Variante ohne Transfernetze: Basis-Router hängen direkt am
Peering-LAN (`100.100.0.0/24`). Das automatische Routing funktioniert
genauso, nur gibt es dann keine Trennung zwischen Provider und Kunde.

## Vergabeliste

Wie eine Registry (RIPE): jede Basis bekommt hier ihre Nummer, bevor sie
ans Netz geht.

| Basis N | Präfix | AS | Core | Transfernetz |
|---|---|---|---|---|
| 0 | `10.0.0.0/16` | 65000 | Dienste-Core | `100.64.0.0/30` |
| 1 | `10.1.0.0/16` | 65001 | | `100.64.1.0/30` |
| 2 | `10.2.0.0/16` | 65002 | | `100.64.2.0/30` |
