# cc-turtles

Programme für CC: Tweaked (CraftOS 1.9) und Advanced Peripherals, geschrieben
für das Modpack FTB Evolution (Minecraft 1.21.1, NeoForge).

## Installieren im Spiel

Empfohlen - der Updater hält den Ordner `/Apps` mit dem Repo gleich:

```
wget https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/update.lua /Apps/update.lua
/Apps/update
```

Danach genügt überall `update`. Er lädt neue und geänderte Apps, löscht
Apps, die es im Repo nicht mehr gibt (nur selbst installierte, eigene
Programme in `/Apps` bleiben), und trägt `/Apps` in den Suchpfad ein.
`update test` zeigt nur an, `update auto an` gleicht bei jedem Start ab,
`update aufraeumen` entfernt alte Kopien aus dem Hauptverzeichnis.

Alternativ einzelne Pakete ins aktuelle Verzeichnis:

```
wget https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/install.lua install
install alles
```

Oder nur ein Paket: `install holz`, `install bergbau`, `install feld`,
`install kampf`, `install office`. Erneutes `install` holt Updates.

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

## Internet (`install netz`)

Ein eigenes kleines Internet aus Computern und Modems:

| Schicht | Umsetzung |
|---|---|
| Ethernet | Frames über Modems (Kanal 6500), MAC = Computer-ID |
| ARP | IP → MAC mit Warteschlange |
| IPv4 | Adresse, Maske, Gateway, statische Routen, TTL, Weiterleiten |
| ICMP | Ping, Traceroute, „unerreichbar“ |
| UDP / TCP | Ports; TCP mit Handshake, Sequenznummern, ACK, Wiederholung, FIN/RST |
| DHCP / DNS | Adressvergabe, Namensauflösung, Server tragen sich selbst ein |
| CTTP (TCP 80) | Web: Seitenformat ccml mit Links, Farben, Formularen, Server-Skripten |
| SMTP (25) / POP3 (110) | Mail, auch zwischen verschiedenen Domains |

| Programm | Aufgabe | Aufruf |
|---|---|---|
| `ipstack.lua`, `ui.lua` | Bibliotheken | – |
| `netzwerk.lua` | Einrichten, Status, Ping, Trace, DNS | `netzwerk einrichten [router]`, `netzwerk ping <ziel>` |
| `router.lua` | Pakete zwischen Netzen weiterleiten | `router` |
| `dhcpserver.lua` | Adressen vergeben | `dhcpserver <von> <bis> [gateway] [dns]` |
| `dnsserver.lua` | Namen auflösen | `dnsserver [weiter-dns]` |
| `webserver.lua` | Webseiten aus `/www` | `webserver <name>` |
| `browser.lua` | Webbrowser | `browser [adresse]` |
| `mailserver.lua` | Mail für eine Domain | `mailserver <domain> [offen\|zu]` |
| `mail.lua` | Mailprogramm | `mail` |
| `netzassistent.lua` | Rolle wählen (Benutzer, DNS, DHCP, Web, Mail, Router), Konfiguration + Autostart schreiben, Verbindung testen | `netzassistent` |

Am einfachsten richtet man jeden Computer mit `netzassistent` ein: er
schreibt `/etc/netz.cfg` und trägt Server in `/startup/50_netz.lua` ein,
damit sie nach jedem Neustart wieder laufen.

Pro Computer immer nur ein Netzwerkprogramm gleichzeitig.

Gemeinsam haben die Turtle-Programme:

- GPS (Ender-Modem) für Position und Blickrichtung, optional
- Geräte aus Advanced Peripherals (Geo Scanner, Environment Detector,
  Player Detector, Chat Box): was nicht angelegt ist, liegt im Inventar,
  die Turtle tauscht selbst
- Brennstoff aus allen Truhen ringsum, Kohle zuerst
- Fortschritt wird gespeichert, nach Neustart geht es weiter
  (für Autostart: `edit startup.lua` → `shell.run("programm")`)

Die Details stehen jeweils oben in der Datei.

## Hinweis

Nicht in jeder Situation im Spiel getestet - zuerst in einer Testwelt ausprobieren.
