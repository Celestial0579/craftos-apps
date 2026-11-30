# craftos-apps

Programme für CC: Tweaked (CraftOS 1.9) und Advanced Peripherals, geschrieben
für das Modpack FTB Evolution (Minecraft 1.21.1, NeoForge).

## Installieren im Spiel

Der Updater hält die gewählten Pakete in `/Apps` aktuell:

```
wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
/Apps/update
```

Beim ersten Start fragt er, welche Pakete dieses Gerät braucht, und schlägt
passende vor (Turtle, Computer, erweiterter Computer). Geladen werden nur
diese Pakete samt Abhängigkeiten – nicht das ganze Repo. Danach genügt
überall `update`; beim Start gleicht er automatisch ab (`update auto aus`
schaltet das ab).

| Befehl | Wirkung |
|---|---|
| `update liste` | alle Pakete, `[x]` = installiert |
| `update installiere holz bergbau` | Pakete dazunehmen |
| `update entferne holz` | Paket entfernen |
| `update installiere alles` | alles |
| `update test` | nur anzeigen, was sich ändern würde |
| `update aufraeumen` | alte Kopien im Hauptverzeichnis löschen |

Kurzform für neue Geräte: `wget …/install.lua install`, dann
`install holz` (holt den Updater und installiert das Paket).

Die Pakete stehen in `pakete.lua`. **Jede neue `.lua`-Datei muss dort in
einem Paket eingetragen werden**, sonst liefert der Updater sie nicht aus
(`update test` zeigt fehlende Einträge).

Ohne HTTP (manche Server schalten es ab): die `.lua`-Dateien einfach ins
Fenster der Turtle bzw. des Computers ziehen.

## Programme

| Programm | Turtle | Aufruf |
|---|---|---|
| `holzfaeller.lua` | Felling Turtle (Axt) | `holzfaeller farm`, `holzfaeller wild [radius]` |
| `bergbau.lua` | Mining Turtle (Spitzhacke) | `bergbau erz <radius> [tiefe]`, `bergbau streifen <laenge> [tiefe]` |
| `feld.lua` | Farming Turtle (Hacke) | `feld <laenge> <breite> [minuten]` |
| `tierfarm.lua` | Melee Turtle (Schwert) | `tierfarm <tier> [bestand] [radius]` |
| `monsterabwehr.lua` | Melee Turtle | `monsterabwehr [radius]` |
| `spielerabwehr.lua` | Melee Turtle | `spielerabwehr <radius> <erlaubt1> [...]` |
| `bodyguard.lua` | Melee Turtle | `bodyguard <besitzer> [abstand] [schutzradius]` |
| `office.lua` | Computer | `office` |
| `desktop.lua` | Erweiterter Computer | `desktop`, `desktop monitor` |

`desktop.lua` ist eine Fensteroberfläche mit Maus: Fenster verschieben,
Größe ändern, minimieren/maximieren, Taskleiste mit Uhr, Startmenü (Klick
auf Start oder Alt antippen), Desktop-Symbole, Dateimanager und
Einstellungen. Office, Browser und Mail erscheinen automatisch, wenn sie
im Hauptverzeichnis liegen.

`kampf.lua` ist die gemeinsame Bibliothek der Melee-Programme und muss
im selben Ordner liegen.

## Internet

Ein eigenes kleines Internet aus Computern und Modems:

| Schicht | Umsetzung |
|---|---|
| Ethernet | Frames über Modems (Kanal 6500), MAC = Computer-ID |
| ARP | IP → MAC mit Warteschlange |
| IPv4 | Adresse, Maske, Gateway, statische Routen, TTL, Weiterleiten |
| ICMP | Ping, Traceroute, „unerreichbar“ |
| UDP / TCP | Ports; TCP mit Handshake, Sequenznummern, ACK, Wiederholung, FIN/RST |
| DHCP / DNS | Adressvergabe, Namensauflösung (A, CNAME, MX, SRV, TXT) |
| CTTP (TCP 80) | Web: Seitenformat ccml mit Links, Farben, Formularen, Server-Skripten |
| SMTP (25) / POP3 (110) | Mail, auch zwischen verschiedenen Domains |

| Programm | Aufgabe | Aufruf |
|---|---|---|
| `ipstack.lua`, `ui.lua` | Bibliotheken | – |
| `netzwerk.lua` | Einrichten, Status, Ping, Trace, DNS | `netzwerk einrichten [router]`, `netzwerk ping <ziel>` |
| `router.lua` | Pakete zwischen Netzen weiterleiten | `router` |
| `dhcpserver.lua` | Adressen vergeben | `dhcpserver <von> <bis> [gateway] [dns]` |
| `dnsserver.lua` | Namen auflösen (A, CNAME, MX, SRV, TXT) | `dnsserver [weiter-dns]` |
| `webserver.lua` | Webseiten aus `/www` | `webserver <name>` |
| `browser.lua` | Webbrowser | `browser [adresse]` |
| `mailserver.lua` | Mail für eine Domain | `mailserver <domain> [offen\|zu]` |
| `mail.lua` | Mailprogramm | `mail` |
| `netzassistent.lua` | Rolle wählen (Benutzer, DNS, DHCP, Web, Mail, Router), Konfiguration + Autostart schreiben, Verbindung testen | `netzassistent` |

Am einfachsten richtet man jeden Computer mit `netzassistent` ein: er
schreibt `/etc/netz.cfg` und trägt Server in `/startup/50_netz.lua` ein,
damit sie nach jedem Neustart wieder laufen.

Pro Computer immer nur ein Netzwerkprogramm gleichzeitig.

### Internet aus mehreren Basen

Empfohlener Adressplan (wie im echten Internet: Internet-Knoten,
Transfernetze, Kundennetze, AS-Nummern): siehe [NETZPLAN.md](NETZPLAN.md).

- **Backbone** über Ender-Modems (z. B. `100.64.0.0/24`), jede Basis ein
  eigenes Netz (`10.N.0.0/24`) hinter einem Router mit zwei Modems.
- **Automatisches Routing** (`bgp.lua`, angelehnt an BGP): jede Basis hat
  eine AS-Nummer; die Router finden sich per Hello (UDP 179) selbst, bauen
  Sitzungen auf (TCP 179) und melden sich ihre Netze mit AS-Pfad.
  Schleifenschutz über den Pfad, bester Weg = kürzester Pfad, ausgefallene
  Nachbarn werden nach 35 s zurückgezogen. Ein zentraler Kern-Router ist
  damit nicht nötig.
- **Firewall** (`/etc/firewall.cfg`): Regeln für Pakete an den Computer
  (`ein`) und durchgeleitete Pakete (`weiter`), mit Verbindungsverfolgung –
  Antworten kommen immer durch. Der Netz-Assistent legt für Router einen
  Grundschutz an: aus der Basis alles, von draußen nur freigegebene Server.

```
standard weiter sperren
erlauben weiter von 10.1.0.0/24
erlauben weiter tcp nach 10.1.0.10 port 80
```

Gemeinsam haben die Turtle-Programme:

- GPS (Ender-Modem) für Position und Blickrichtung, optional
- Geräte aus Advanced Peripherals (Geo Scanner, Environment Detector,
  Player Detector, Chat Box): was nicht angelegt ist, liegt im Inventar,
  die Turtle tauscht selbst
- Brennstoff aus allen Truhen ringsum, Kohle zuerst
- Fortschritt wird gespeichert, nach Neustart geht es weiter
  (für Autostart: `edit startup.lua` → `shell.run("programm")`)

Die Details stehen jeweils oben in der Datei.

## Enterprise-Infrastruktur

Ein optionaler Aufsatz auf dem Netzwerk-Stack: Active Directory, Netzlaufwerke,
Smartcard-2FA und ein KI-Gateway. Alles wird über den Updater als getrennte
Pakete installiert (Server-Code braucht nur der Server, Clients nur den Client).

### Übersicht

```
  Desktop-Client            AD Domain Controller       SMB-Fileserver
  ┌────────────────┐        ┌──────────────────┐       ┌──────────────┐
  │ Login-Screen   │        │ LDAP-Verzeichnis │       │ Disk Drives  │
  │ /net VFS-Overlay│──TCP──▶│ Challenge-Response│       │ ACLs, Locks  │
  │ Smartcard-2FA  │  389   │ SSO-Tokens, GPOs │       │ Base64-Chunks│
  │ GPO-Engine     │        └──────────────────┘       └──────────────┘
  │ AI-Chat        │               ▲                          ▲
  └───────┬────────┘               │ token_introspect         │ TCP 445
          │                        │                          │
          └────────────────────────┴──────────────────────────┘
                                   │
                           ┌───────┴──────┐
                           │ AI-Gateway   │
                           │ OpenAI Proxy │
                           │ Rate-Limit   │
                           └──────────────┘
                              TCP 8080
```

### Module

| Programm | Aufgabe | Aufruf |
|---|---|---|
| `ad_dc.lua` | Domain Controller (LDAP, SSO, GPOs) | `ad_dc [port]` |
| `ad_admin.lua` | Benutzer, Service-Accounts, Smartcards, GPOs verwalten | `ad_admin users`, `ad_admin add <uid> <pass>` |
| `ad_client.lua` | Client-Bibliothek (Login, Token, GPOs) | `require("ad_client")` |
| `smb_server.lua` | Zentraler Fileserver mit Disk Drives | `smb_server [port]` |
| `smb_client.lua` | Transparentes `/net`-VFS-Overlay + Daemon | `require("smb_client")` |
| `smartcard.lua` | Hardware-Smartcard-2FA via Floppy Disk | `require("smartcard")` |
| `smartcard_admin.lua` | Smartcards ausstellen und widerrufen | `smartcard_admin issue <uid>` |
| `ai_gateway.lua` | OpenAI Responses API Proxy | `ai_gateway [port]` |
| `ai_client.lua` | AI-Client-Bibliothek (Chat, Tool-Calling) | `require("ai_client")` |
| `ai_chat.lua` | Chat-App und Log-Analyse | `ai_chat` |
| `ent_krypto.lua` | SHA-256, HMAC, KDF, Base64 (rein Lua) | `require("ent_krypto")` |
| `ent_proto.lua` | NDJSON-Framing, SRV-Discovery | `require("ent_proto")` |

### Schnellstart

**1. Domain Controller einrichten** (ein dedizierter Computer):

```
update installiere ad-dc dnsserver dhcpserver
netzwerk einrichten
ad_dc
```

Beim ersten Start zeigt er das initiale Admin-Passwort. DNS-Einträge
(`dc.ad.local`, `_ldap._tcp.ad.local`) werden automatisch registriert.

**2. SMB-Fileserver** (Computer mit angeschlossenem Disk Drive):

```
update installiere smb-server
smb_server
```

Erstellt automatisch Freigaben (`public`, `profiles`, `apps`) auf dem
erkannten Disk Drive und registriert sich im DNS.

**3. Desktop-Client mit AD-Login:**

```
update installiere desktop smb-client smartcard ad-admin ai-client
```

In `/etc/ad.cfg` eintragen (oder über `netzassistent`):

```lua
{ domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 }
```

Beim nächsten Start von `desktop` erscheint ein Login-Screen.
Nach der Anmeldung:
- `/net` ist im Dateimanager sichtbar (Netzlaufwerke)
- GPOs (Netzlaufwerke, PATH, Lockdown) werden angewendet
- Smartcard einstecken → PIN statt Passwort; rausziehen → Auto-Lock

**4. AI-Gateway** (Computer mit HTTP-Zugang):

In `/etc/ai_gateway.cfg` den `apiKey` eintragen, dann:

```
update installiere ai-gateway
ai_gateway
```

Auf Clients: `ai_chat` im Desktop starten.

**5. Turtle mit Service-Account:**

Auf dem Admin-PC: `ad_admin service turtle1 /disk/turtle1.key`

Die Key-Datei auf die Turtle kopieren (als `/etc/ad_machine.key`).
Die Turtle meldet sich dann automatisch ohne Passwort am AD an und kann
`ai_client` oder `/net` nutzen.

### DNS-Records

Der DNS-Server unterstützt typisierte Records (`A`, `CNAME`, `MX`, `SRV`,
`TXT`). Server tragen sich automatisch ein; feste Einträge stehen in
`/etc/dns_fest`:

```
dc.ad.local A 10.1.0.10
www.ad.local CNAME web.ad.local
firestrike.mc MX 10 mail.firestrike.mc
_ldap._tcp.ad.local SRV 10 10 389 dc.ad.local
```

Damit kann z. B. `firestrike.mc` gleichzeitig Webserver (A-Record) und
Mailserver (MX → `mail.firestrike.mc`) sein.

### Smartcard-2FA

Eine Floppy Disk wird zur Hardware-Smartcard:

```
smartcard_admin issue alice         # fragt nach PIN, schreibt .smartcard auf die Diskette
```

Das Zertifikat ist kryptografisch an die unveränderliche `disk.getID()`
gebunden. Kopieren auf eine andere Diskette scheitert. Am Desktop:
Smartcard einstecken → PIN eingeben statt Passwort. Karte ziehen →
sofortiger Auto-Lock, Token wird widerrufen, SMB-Locks freigegeben.

### Protokoll-Spezifikation

Alle Details zu den Paketformaten, Challenge-Response, ACLs und
Schnittstellen stehen in [PROTOCOL.md](PROTOCOL.md).

## Hinweis

Nicht in jeder Situation im Spiel getestet – zuerst in einer Testwelt ausprobieren.
