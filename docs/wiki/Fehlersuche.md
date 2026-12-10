# Fehlersuche

Immer von innen nach außen prüfen:

```
netzwerk status              # eigene Adresse, Gateway, ARP-Tabelle
netzwerk ping 10.N.0.1       # eigener Router
netzwerk ping 10.0.0.53      # Root-DNS (über das Backbone)
netzwerk trace <ziel>        # wo bleibt es hängen?
netzwerk dns <name>          # Namensauflösung
```

## Häufige Probleme

| Symptom | Ursache | Lösung |
|---|---|---|
| „Kein Modem angeschlossen“ | Modem fehlt oder ist aus | Kabel-Modem anklicken (rot = an) |
| Ping zum eigenen Router geht nicht | falsches Netz/Maske, Kabel unterbrochen | `netzwerk status`, Kabel prüfen |
| Router zeigt keine Nachbarn | Ender-Modem fehlt, falsche Adresse oder Maske im Transfernetz | beide Seiten: `100.64.N.1` / `100.64.N.2`, Maske `255.255.255.252` |
| Nachbar bleibt auf „aus“ | Firewall sperrt TCP 179, oder AS-Nummer passt nicht | Grundschutz erlaubt 179; feste Nachbarn mit richtiger AS? |
| Wege fehlen, obwohl Sitzung steht | doppelte AS-Nummer | jede AS nur einmal vergeben ([Netzplan](Netzplan#as-nummern)) |
| Andere Standorte erreichbar, Server nicht | Firewall-Freigabe fehlt | [Freigaben](HowTo-Dienste#firewall-freigaben) im Ziel-Router |
| Namen werden nicht aufgelöst | DNS fehlt oder Weiter-DNS nicht gesetzt | DNS `10.0.0.53` bzw. Weiter-DNS am eigenen DNS |
| „Eintrag gehört …“ beim Serverstart | Name schon von anderer IP belegt | anderen Namen wählen oder Eintrag am DNS löschen (`/etc/dns_eintraege`) |
| DHCP-Client bekommt keine Adresse | DHCP-Server läuft nicht im selben Kabelnetz | DHCP pro Standort, feste IP für den Server |
| Nach Ausfall eines Cores ~35 s keine Verbindung | normal: Haltezeit | danach übernimmt die Zweitanbindung |
| Desktop: kein Login-Bildschirm | `/etc/ad.cfg` fehlt | `netzassistent` → Enterprise-Client |
| „DC hat keinen Cryptographic Accelerator“ | Block fehlt am DC | Accelerator anschließen, DC neu starten |
| Smartcard: „readonly“ beim Ausstellen | Karte ist schon ausgestellt | neue Karte nehmen |
| Smartcard: „gesperrt“ | zu viele falsche PINs | `smartcard_admin unlock <uid>` |
| Desktop sperrt mitten in der Arbeit | Anmeldung abgelaufen, Verlängerung ging nicht (DC nicht erreichbar, Konto deaktiviert, Passwort geändert, Karte gesperrt, Höchstdauer erreicht) | DC erreichbar? Neu anmelden |
| Desktop sperrt jede Stunde | DC ohne TLS: dann keine Verlängerung | TLS einrichten (`tls_ca`) oder `erneuerungOhneTls = true` am DC |
| `/net`: „Datei wird gerade verwendet“ | anderer Rechner hat sie offen | warten: offene Dateien werden spätestens nach `lockTtl` (Standard 60 s) frei, wenn der andere Rechner weg ist |
| Einstellungen fehlen am anderen Rechner | Fileserver war beim Ändern nicht erreichbar | am ersten Rechner sperren oder neu anmelden – dann wird hochgeladen (außer, am Fileserver liegt schon eine neuere Änderung) |
| Taskleiste zeigt „Profilfehler“ | Roaming-Profil ließ sich nicht laden | Rechner-Einstellungen gelten; Fileserver und `/net/profiles/<benutzer>/desktop.cfg` prüfen, neu anmelden |

## Router-Anzeige lesen

```
Router laeuft (Strg+T beendet)
 top: 100.64.3.2 / 255.255.255.252
 bottom: 10.3.0.1 / 255.255.255.0
Weiter: 1520  Verworfen: 3  Gesperrt: 12
BGP AS 65003 - Nachbarn:
  100.64.3.1  AS 64514  aktiv  5 Wege
```

- **Verworfen** steigt stark → kein Weg zum Ziel (Route fehlt).
- **Gesperrt** steigt → Firewall blockiert; ist das gewollt?
- Unterste Zeile = letzte Meldung des Routings (Sitzung auf/ab).

## Ein Netzwerkprogramm pro Computer

DNS, DHCP, Webserver, Router … laufen jeweils auf einem **eigenen**
Computer. Der Desktop teilt sich den Netzwerk-Stack mit seinen Fenstern –
dort laufen Browser, Mail und AI-Chat gleichzeitig.

## Selbst testen (ohne Minecraft)

Mit [CraftOS-PC](https://www.craftos-pc.cc/) lässt sich das komplette Netz
am PC nachstellen:

```
python tests/run.py backbone --craftos "C:\Pfad\CraftOS-PC_console.exe"
```

Das Szenario baut zwei Cores, zwei Standorte, Root-DNS und Webserver auf
und prüft Routing, DNS, Firewall und den Ausfall eines Cores. Weitere
Szenarien: `syntax`, `tls`, `dienste` (DNS, DHCP, Mail über MX),
`enterprise` (AD, Smartcard, SMB, KI), `desktop` (Login, Sperren,
Token-Erneuerung, Roaming-Profil, GPO), `sitzung` (Verlängerung nur
über TLS, Höchstdauer) und `smb` (Datei-Sperren, abgebrochenes Schreiben).
Ohne Namen laufen alle.
