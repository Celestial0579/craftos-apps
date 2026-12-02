# craftos-apps Wiki

Programme für CC: Tweaked (CraftOS 1.9) im Modpack **FTB Evolution**: Turtles,
Desktop, ein eigenes Internet aus Modems und eine Enterprise-Infrastruktur
(Active Directory, Netzlaufwerke, Smartcards, KI-Gateway).

## Einrichten – Schritt für Schritt

| Seite | Inhalt |
|---|---|
| [Netzplan](Netzplan) | Adressen, AS-Nummern, Namen – erst lesen, dann bauen |
| [HowTo: Erster Standort](HowTo-Erster-Standort) | Ein einzelnes Netz: Router, DNS, DHCP, Clients |
| [HowTo: Backbone](HowTo-Backbone) | Internet-Knoten und Core-Router mit Ender-Modems |
| [HowTo: Standort anbinden](HowTo-Standort-anbinden) | Eine neue Basis ans Backbone hängen, Zweitanbindung |
| [HowTo: Dienste](HowTo-Dienste) | Root-DNS, Web- und Mailserver, Firewall-Freigaben |
| [HowTo: Enterprise](HowTo-Enterprise) | Domain Controller, SMB, Desktop-Login, NFC-Smartcards, KI |
| [HowTo: Mobil](HowTo-Mobil) | Pocket-Computer mit Funk: Zugangspunkte, Roaming, Anmeldung unterwegs |
| [Modpack-Peripherie](Modpack-Peripherie) | Welche Mod-Blöcke ein Computer ansprechen kann, Apps dafür |
| [Fehlersuche](Fehlersuche) | Typische Probleme und wie man sie findet |

## Begriffe in 30 Sekunden

| Begriff | Bedeutung |
|---|---|
| **Standort / Basis** | Ein Stützpunkt eines Spielers oder Teams mit eigenem Netz `10.N.0.0/16` |
| **Backbone** | Verbindet die Standorte. Besteht aus Core-Routern mit Ender-Modems |
| **Internet-Knoten** | Gemeinsames Netz (`100.100.0.0/24`), in dem sich die Core-Router treffen |
| **Core-Router** | Router eines „Providers“ im Backbone |
| **Basis-Router** | Router eines Standorts: ein Modem zum Backbone, eins ins Haus-Netz |
| **Transfernetz** | Kleines Netz (`/30`) nur zwischen einem Core und einem Basis-Router |
| **AS-Nummer** | Nummer eines Routers für das automatische Routing (`bgp.lua`) |

## Was du brauchst

- Für jeden Router einen **Computer** (normal reicht) mit mehreren Modems.
- **Ender-Modems** für alles, was weit reicht (Backbone, Transfernetze),
  **Kabel-Modems** (Wired Modem + Networking Cable) innerhalb eines Standorts.
- Auf jedem Gerät den Updater:

```
wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
/Apps/update
```

> Die Seiten liegen versioniert im Repo unter `docs/wiki/`. Änderungen bitte
> dort machen – ein Workflow überträgt sie ins Wiki.
