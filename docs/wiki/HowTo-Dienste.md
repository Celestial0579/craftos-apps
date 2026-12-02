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
`NETZ` = `10.1.0.0/24`, eine einzelne IP oder `*`.

## Ports

| Port | Dienst |
|---|---|
| UDP 53 | DNS |
| UDP 67 | DHCP |
| TCP 80 | Web (CTTP) |
| TCP 443 | Web verschlüsselt (CTTPS) |
| TCP 25 / 110 | Mail (SMTP / POP3) |
| TCP 465 / 995 | Mail verschlüsselt (SMTPS / POP3S) |
| UDP+TCP 179 | Routing (Hello / Sitzungen) |
| TCP 389 | AD Domain Controller |
| TCP 445 | SMB-Fileserver |
| TCP 8080 | AI-Gateway |
