# HowTo: Dienste (DNS, Web, Mail, Firewall)

## Root-DNS (Basis 0)

Der Root-DNS ist der zentrale Namensdienst für alle Standorte:
**`10.0.0.53`** in Basis 0.

1. Basis 0 wie einen normalen Standort aufbauen
   ([HowTo: Erster Standort](HowTo-Erster-Standort)) mit Router `10.0.0.1`,
   AS `65000`, Transfernetz `100.64.0.0/30` zum Dienste-Core.
2. Eigener Computer: `netzassistent` → **DNS-Server**
   - IP `10.0.0.53`, Maske `255.255.255.0`, Gateway `10.0.0.1`
   - Weiter-DNS: **leer** (er ist die Wurzel)
3. Im Router von Basis 0 freigeben (`/etc/firewall.cfg`):

   ```
   erlauben weiter udp nach 10.0.0.53 port 53
   ```

### Feste Einträge

Server tragen sich beim Start selbst ein. Feste Einträge (z. B. für Geräte
ohne eigenen Server) stehen am DNS-Server in `/etc/dns_fest`:

```
shop.mc 10.1.1.10
www.shop.mc CNAME shop.mc
post.mc MX 10 mail.post.mc
_ldap._tcp.firma.mc SRV 10 10 389 dc.firma.mc
```

### Eigener DNS pro Standort (optional)

Spart Wege und funktioniert auch, wenn das Backbone weg ist:
`netzassistent` → DNS-Server, Weiter-DNS **`10.0.0.53`**.

## Webserver

`netzassistent` → **Webserver**, feste Adresse z. B. `10.1.1.10`, Name `shop.mc`.

- Seiten liegen in `/www` (`.ccml`, `.txt`, `.lua` für Server-Skripte).
- Beim ersten Start wird eine Beispielseite mit Gästebuch angelegt.
- Aufrufen: `browser shop.mc`
- Mit Zertifikat (`/etc/tls_server.key`) zusätzlich verschlüsselt als
  **CTTPS auf Port 443**, siehe [HowTo: Enterprise](HowTo-Enterprise),
  Abschnitt „Web und Mail verschlüsseln“.

## Mailserver

`netzassistent` → **Mailserver**, Domain z. B. `post.mc`.

- *Offen*: jeder legt sich im Mailprogramm selbst ein Konto an.
- *Zu*: Konten am Server: `mailserver post.mc konto <name> <passwort>`.
- Mail zwischen Domains läuft über MX-Einträge im DNS.
- Mit Zertifikat für `mail.post.mc` und `post.mc` zusätzlich **SMTPS 465**
  und **POP3S 995**. Zwischen Mailservern wird dann verschlüsselt
  zugestellt, wo der andere Server es kann.

## Git-Spiegel

Ohne Anmeldung erlaubt GitHub 60 Abfragen pro Stunde – für alle Computer
des Minecraft-Servers zusammen. Der Git-Spiegel holt den Stand der Apps
einmal je Takt (Standard 5 Minuten, und nur bei neuem Commit mehr als eine
Abfrage) und verteilt ihn im Netz. Alle anderen Computer laden von ihm und
brauchen selbst **kein HTTP**.

1. Eigener Computer **mit HTTP** in Basis 0, feste IP **`10.0.0.80`**:

   ```
   update installiere gitspiegel
   netzwerk einrichten          # kein DHCP: IP 10.0.0.80, Gateway 10.0.0.1, DNS 10.0.0.53
   ```

2. An der CA ein Zertifikat ausstellen (siehe
   [HowTo: Enterprise](HowTo-Enterprise), „Web und Mail verschlüsseln“) und
   auf dem Spiegel als `/etc/tls_server.key` ablegen:

   ```
   tls_ca ausstellen /disk/git.key git.mc 10.0.0.80
   ```

3. Starten: `gitspiegel`. Für den Autostart `/startup/50_gitspiegel.lua`
   mit `shell.run("/Apps/gitspiegel.lua")` anlegen.
4. Im Router von Basis 0 freigeben:

   ```
   erlauben weiter tcp nach 10.0.0.80 port 443
   ```

Auf den anderen Computern ist nichts zu tun: Mit Netz und
`/etc/tls_ca.pub` fragt `update` von selbst zuerst `git.mc` und meldet
„Update … von git.mc (TLS)“. Antwortet der Spiegel nicht, geht es wie
bisher zu GitHub.

Ohne CA geht es auch verschlüsselt (TOFU): Beim ersten `update` von Hand
merkt sich der Computer den Schlüssel von `git.mc` und zeigt den
Fingerabdruck – mit dem vergleichen, den `tls_ca selbst` am Spiegel
gezeigt hat. Danach nimmt `update` nur noch diesen Schlüssel. Der
Abgleich beim Start merkt sich nie einen neuen. Risiko: Wer beim ersten
Kontakt einen falschen `git.mc` betreibt, würde gemerkt und könnte
Programme ausliefern – deshalb den Fingerabdruck vergleichen.

| Befehl | Wirkung |
|---|---|
| `update quelle` | zeigt, woher geladen wird |
| `update quelle auto` | erst Spiegel, dann GitHub (Standard) |
| `update quelle github` / `spiegel [name]` | nur GitHub / nur den Spiegel (anderer Name möglich) |
| `update quelle klartext an` | Spiegel auch ohne TLS – nur, solange es keine CA gibt, nur von Hand (beim Start nie), mit Warnzeile |
| `update version` | Versionen auf dem Spiegel |
| `update version <commit>` | auf diesem Stand bleiben (z. B. nach einem fehlerhaften Update) |
| `update version aktuell` | wieder dem neuesten Stand folgen |

Im Browser zeigt `git.mc` die gespeicherten Versionen und ihre Dateien.

Ohne TLS nimmt `update` den Spiegel nicht: Sonst könnte jeder, der einen
Computer `git.mc` nennt, allen anderen Programme unterschieben. `klartext an`
wirkt nur, solange es keine CA gibt, und nie beim automatischen Abgleich
beim Start.

Einen älteren Stand als den installierten nimmt `update` nicht von selbst
(etwa nach einem Force-Push auf GitHub), sondern meldet „bleibe dabei“.
Einzelne Computer holen ihn mit `update version <commit>`; für alle zurück
geht es mit einem neuen Commit (`git revert`).

Einstellungen in `/etc/gitspiegel.cfg` (wird beim ersten Start angelegt):

| Feld | Bedeutung |
|---|---|
| `name` | DNS-Name, Standard `git.mc` |
| `takt` | Sekunden zwischen zwei Abfragen, Standard 300 |
| `versionen` | wie viele Stände aufgehoben werden, Standard 5 |
| `repos` | `{ { repo = "Celestial0579/craftos-apps", zweig = "main" }, ... }` |
| `pakete` | nur diese Pakete spiegeln, z. B. `{ "browser", "mail" }` (spart Platz) |

Platz: ein vollständiger Stand braucht gepackt rund 310 KB, der Spiegel
selbst rund 270 KB. Jede weitere Version kostet nur die geänderten Dateien.
Wird es knapp, räumt der Spiegel alte Versionen weg.

## Firewall-Freigaben

Der Grundschutz des Netz-Assistenten lässt von außen **nur Antworten**
herein. Jeder Server, der von anderen Standorten erreichbar sein soll,
braucht eine Freigabe im **Basis-Router** (`/etc/firewall.cfg`):

```
erlauben weiter tcp nach 10.1.1.10 port 80     # Web
erlauben weiter tcp nach 10.1.1.10 port 443    # Web verschlüsselt (CTTPS)
erlauben weiter tcp nach 10.1.1.20 port 25     # Mail (SMTP)
erlauben weiter tcp nach 10.1.1.20 port 465    # Mail verschlüsselt (SMTPS)
erlauben weiter tcp nach 10.1.1.20 port 110    # Mail (Abruf)
erlauben weiter tcp nach 10.1.1.20 port 995    # Mail-Abruf verschlüsselt (POP3S)
erlauben weiter udp nach 10.1.0.53 port 53     # eigener DNS
```

Für den Git-Spiegel in Basis 0 (Router von Basis 0):

```
erlauben weiter tcp nach 10.0.0.80 port 443    # Git-Spiegel (CTTPS)
```

Regeln werden von oben nach unten geprüft, die **erste passende gilt**.
Freigaben also **vor** eine `sperren`-Zeile schreiben. Nach Änderungen den
Router neu starten; Tippfehler zeigt `router` als
„Firewall: Fehler in Zeile …“ an.

Syntax:

```
standard <ein|weiter> <erlauben|sperren>
<erlauben|sperren> <ein|weiter> [tcp|udp|icmp] [von NETZ] [nach NETZ] [port N]
```

`ein` = Pakete an den Router selbst, `weiter` = durchgeleitete Pakete.

## NAT und Portweiterleitung

Mit NAT erscheinen alle Computer einer Basis draußen unter der Adresse des
Routers. Mehrere Basen können denselben Adressbereich nutzen, z. B. jede
`10.0.0.0/24`. Einschalten im `netzassistent` (Rolle Router): Frage
„NAT einschalten?“, dann das Modem nach draußen wählen. Oder von Hand in
`/etc/netz.cfg` des Routers:

```lua
nat = { aussen = "top" },
```

Server in der Basis werden mit einer **Portweiterleitung** in
`/etc/firewall.cfg` erreichbar. Eine eigene `erlauben`-Zeile braucht es
dafür nicht:

```
weiterleiten tcp 80 nach 10.0.0.10             # Web
weiterleiten tcp 443 nach 10.0.0.10            # Web verschlüsselt
weiterleiten tcp 25 nach 10.0.0.20             # Mail
weiterleiten tcp 8080 nach 10.0.0.11 port 80   # zweiter Webserver
```

- Server tragen sich beim DNS draußen automatisch mit der Router-Adresse ein.
- Auch aus der eigenen Basis ist der Server unter seinem Namen erreichbar
  (der Router leitet die Anfrage zurück nach innen).
- Traceroute und Ping gehen durch NAT. `router` zeigt die Zahl der
  Verbindungen und Weiterleitungen.
- BGP meldet nur noch die äußere Adresse des Routers, das innere Netz bleibt
  verborgen.

Genaue Regeln: [PROTOCOL.md](https://github.com/Celestial0579/craftos-apps/blob/main/PROTOCOL.md), Abschnitt 10.
`NETZ` = `10.1.0.0/24`, eine einzelne IP oder `*`.

## Ports

| Port | Dienst |
|---|---|
| UDP 53 | DNS |
| UDP 67 | DHCP |
| TCP 80 | Web (CTTP), Git-Spiegel |
| TCP 443 | Web verschlüsselt (CTTPS), Git-Spiegel |
| TCP 25 / 110 | Mail (SMTP / POP3) |
| TCP 465 / 995 | Mail verschlüsselt (SMTPS / POP3S) |
| UDP+TCP 179 | Routing (Hello / Sitzungen) |
| TCP 389 | AD Domain Controller |
| TCP 445 | SMB-Fileserver |
| TCP 8080 | AI-Gateway |
