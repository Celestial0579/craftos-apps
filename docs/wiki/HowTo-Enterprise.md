# HowTo: Enterprise (AD, Netzlaufwerke, Smartcards, KI)

Ein Firmennetz in einem Standort: zentrale Benutzer, Login am Desktop,
Netzlaufwerke unter `/net`, NFC-Smartcards und ein KI-Gateway.
Protokoll-Details: [PROTOCOL.md](https://github.com/Celestial0579/craftos-apps/blob/main/PROTOCOL.md).

Beispiel im Server-Netz von Standort 1 mit Domain `ad.local`:

| Rolle | IP | Name | Zusatz-Blöcke |
|---|---|---|---|
| Domain Controller | `10.1.1.10` | `dc.ad.local` | **Cryptographic Accelerator** |
| SMB-Fileserver | `10.1.1.11` | `smb.ad.local` | Disk Drive(s) mit Diskette |
| AI-Gateway | `10.1.1.12` | `ai.ad.local` | – (braucht HTTP) |
| Ausstellungs-PC | fest | – | NFC Reader + Cryptographic Accelerator |
| Desktops | DHCP | – | Erweiterter Computer, NFC Reader |

Jede Rolle auf einem **eigenen Computer**.

> Für den Desktop-Login muss DNS laufen (die Clients finden den DC über
> `_ldap._tcp.<domain>`). Ohne DNS stattdessen IP-Adressen eintragen.

## 1. Domain Controller

```
update installiere ad-dc
netzassistent          # -> AD Domain Controller
```

- Feste IP, Domain `ad.local`, Hostname `dc.ad.local`.
- **Service-Secret** setzen (beliebiger langer Text). SMB-Server und
  AI-Gateway müssen denselben Wert bekommen.
- **Cryptographic Accelerator** an den Computer – ohne ihn kein
  Smartcard-Login, und Zufallswerte sind schwächer.

Beim **ersten Start** zeigt der DC das Admin-Passwort **einmal** an.
Notieren, dann sofort ändern:

```
ad_admin add admin <neues-passwort> admin
```

Benutzer anlegen:

```
ad_admin add alice <passwort>          # normaler Benutzer
ad_admin add bob <passwort> admin      # Domain Admin
ad_admin users
```

Nach 5 falschen Passwörtern wird ein Konto gebremst (30 s, dann länger).

## 2. SMB-Fileserver

```
update installiere smb-server
netzassistent          # -> SMB-Fileserver
```

Disk Drive mit Diskette anschließen. Beim ersten Start entstehen
`public`, `profiles` (jeder sieht nur sein eigenes Profil) und `apps`
(nur Admins dürfen schreiben).

**Offene Dateien:** Eine Datei auf `/net` wird beim Schließen gespeichert.
Bricht ein Programm vorher ab (Strg+T, Netz weg, Zeitlimit), bleibt die
alte Datei unverändert – nie leer oder halb geschrieben. Wer eine Datei
offen hat, sperrt sie für andere (Schreiben exklusiv, Lesen gemeinsam).
Vergessene oder lange unbenutzte Dateien (`handleLeerlauf` in
`/etc/smb.cfg`, Standard 600 s) gibt der Rechner von selbst wieder frei;
ist er ganz weg, löst der Fileserver die Sperre nach `lockTtl`
(`/etc/smb_server.cfg`, Standard 60 s).

## 3. Desktops

```
update installiere desktop smb-client smartcard ai-client
netzassistent          # -> Enterprise-Client
desktop
```

Der Desktop startet mit einem Login-Bildschirm (nicht mit Strg+T zu
umgehen). Nach dem Login: `/net` im Dateimanager, Gruppenrichtlinien
werden angewendet, die Einstellungen wandern mit (Roaming Profile).

### Sitzung und Sperren

- **Startmenü → „Sperren / Abmelden“** deckt den Bildschirm sofort ab,
  gibt offene Dateien auf `/net` frei und zeigt den Login. Meldet sich ein
  anderer Benutzer an, werden die Fenster des Vorgängers geschlossen.
- **Token-Erneuerung:** Eine Anmeldung gilt `tokenTtl` Sekunden
  (`/etc/ad_dc.cfg`, Standard 3600). Solange der Desktop läuft, verlängert
  er sie bei 80 % der Laufzeit automatisch beim DC. Ist der DC dann nicht
  erreichbar, das Konto deaktiviert oder die Smartcard gesperrt, gibt es
  keine Verlängerung – der Desktop sperrt, sobald die Zeit abgelaufen ist.
- **Höchstdauer:** Auch mit Verlängerung endet eine Sitzung nach
  `maxSitzungStunden` (Standard 12, `0` = unbegrenzt); danach sperrt der
  Desktop und man meldet sich neu an.
- **Nur mit TLS:** Das Geheimnis für die Verlängerung gibt der DC nur über
  TLS aus. Ohne TLS endet jede Sitzung nach `tokenTtl`. Wer das Risiko
  kennt (im Klartext kann ein Mithörer die Sitzung bis zur Höchstdauer
  verlängern), schaltet es mit `erneuerungOhneTls = true` trotzdem ein.
- Wird ein Konto deaktiviert, beendet der DC seine Sitzungen sofort; ein
  neues Passwort (`ad_admin add`) oder ein neuer Dienstschlüssel
  (`ad_admin service`) ebenso.
- Nach einem Neustart des DC sind alle Anmeldungen ungültig: `/net` geht
  erst nach erneuter Anmeldung wieder, der Desktop sperrt spätestens beim
  Ablauf.

### Roaming-Profil

Mit der Gruppenrichtlinie `roamingProfile=true` (in der Standard-Richtlinie
eingeschaltet) gehören die Desktop-Einstellungen (Hintergrund, Uhr) dem
Benutzer statt dem Rechner:

- Gespeichert wird sofort beim Ändern: auf dem Fileserver unter
  `/net/profiles/<benutzer>/desktop.cfg` und als Kopie auf dem Rechner.
  Zum Profil gehören nur Hintergrund und Uhr – die Programme auf dem
  Desktop bleiben Sache des Rechners.
- Ist der Fileserver gerade nicht erreichbar, bleibt die Änderung lokal
  und wird beim Sperren, Abmelden oder der nächsten Anmeldung hochgeladen –
  außer, auf dem Fileserver liegt inzwischen eine neuere Änderung (z. B.
  von einem anderen Rechner). Die neuere Änderung gewinnt.
- Beim Anmelden gilt das Profil vom Fileserver; ohne Fileserver die lokale
  Kopie. Andere Benutzer am selben Rechner sehen es nicht.
- Eine kaputte Profildatei wird ignoriert. Lässt sich gar kein Profil
  laden, gelten die Einstellungen des Rechners und die Taskleiste zeigt
  „Profilfehler“.
- Fileserver oder DC weg? Sperren und Anmelden warten höchstens ein paar
  Sekunden (ca. 5 s) und machen dann ohne sie weiter.

### Gruppenrichtlinien setzen

```
ad_admin gpo                                   # alle GPOs anzeigen
ad_admin gpo set kiosk user:bob 50 lockdown.disableShell=true lockdown.allowedApps=Dateien,Mail
ad_admin gpo del kiosk
```

Ziel: `all`, `user:<uid>`, `group:<gruppe>` oder `computer:<id>`; die
höhere Priorität gewinnt. Einstellungen: `roamingProfile`, `pathExtra`,
`netDrives`, `lockdown.disableTerminate`, `lockdown.disableRun`,
`lockdown.disableLua`, `lockdown.disableShell`, `lockdown.allowedApps`.
Änderungen gelten ab der nächsten Anmeldung bzw. Token-Erneuerung.
Domain Admins sind vom Lockdown ausgenommen.

## 4. NFC-Smartcards

Benötigt die Mod **Classic Peripherals** (in FTB Evolution enthalten).

| Wo | Block |
|---|---|
| Domain Controller | Cryptographic Accelerator |
| Ausstellungs-PC | NFC Reader + Cryptographic Accelerator |
| Desktops | NFC Reader |

### Karte ausstellen

An einem **geschützten Ort** (niemand mit Pocket Computer in der Nähe):

```
update installiere smartcard-admin
smartcard_admin issue alice
```

1. PIN zweimal eingeben (mind. 4 Zeichen).
2. Mit Admin-Konto anmelden.
3. **Neue, leere** NFC-Karte an den Leser halten → Schlüssel wird
   geschrieben, Karte wird schreibgeschützt.
4. Karte **noch einmal** an den Leser halten → Karte wird am DC registriert.

### Anmelden

Am Desktop: Karte an den NFC Reader halten → PIN eingeben.

- Eigene Karte erneut durchziehen oder Leser abbauen → **sofort gesperrt**.
- 5 falsche PINs → Karte gesperrt: `smartcard_admin unlock alice`.
- Karte verloren: `smartcard_admin revoke alice`, dann neue ausstellen.
- Bereits ausgestellte Karten lassen sich nicht neu beschreiben (Schutz).

## 5. AI-Gateway

```
update installiere ai-gateway
netzassistent          # -> AI-Gateway (API-Key wird hier eingegeben)
```

Der API-Key bleibt in `/etc/ai_gateway.cfg` **nur auf diesem Computer**.
Nie in Screenshots zeigen oder ins Repo kopieren. Am Desktop: `ai_chat`.

## 6. Verschlüsselung (TLS) – dringend empfohlen

Ohne TLS kann **jeder** mit einem Ender-Modem den Verkehr mitlesen, auch
die Anmelde-Tokens. Mit TLS ist alles verschlüsselt und gegen Änderung
geschützt.

1. Einen **eigenen, geschützten Computer** als Zertifizierungsstelle (CA)
   nehmen – ohne Netzdienste, ideal mit Cryptographic Accelerator:

   ```
   update installiere tls-ca
   tls_ca init
   ```

2. Für jeden Server ein Zertifikat ausstellen (auf Diskette):

   ```
   tls_ca ausstellen /disk/dc.key  dc.ad.local  10.1.1.10
   tls_ca ausstellen /disk/smb.key smb.ad.local 10.1.1.11
   tls_ca ausstellen /disk/ai.key  ai.ad.local  10.1.1.12
   ```

   Die Datei auf dem jeweiligen Server als **`/etc/tls_server.key`**
   ablegen, Server neu starten. Er meldet dann „TLS aktiv“.
3. **`/etc/tls_ca.pub`** auf **alle** Computer kopieren (Clients und Server).
   Clients benutzen TLS automatisch, sobald die Datei da ist – und
   verbinden sich dann **nur noch** mit Servern, deren Zertifikat von deiner
   CA stammt und zum Namen passt.

> Erst alle Server umstellen, dann die Clients. Für AD, SMB und KI gilt:
> Ein Client mit `tls_ca.pub` erreicht keinen dieser Server ohne TLS mehr
> (gewollt: sonst könnte ein Angreifer TLS einfach abschalten).
>
> `/etc/tls_ca.key` verlässt **nie** den CA-Computer. Zertifikate gelten
> ein Jahr. Auf eine Diskette im Tresor sichern: `/etc/tls_ca.key`,
> `/etc/tls_ca.register` und `/etc/tls_ca.sperrliste`.

### Web und Mail verschlüsseln

Webserver und Mailserver bekommen ihr Zertifikat genauso:

```
tls_ca ausstellen /disk/shop.key shop.mc 10.1.1.10
tls_ca ausstellen /disk/post.key mail.post.mc post.mc
```

Der Mailserver braucht beide Namen: `mail.<domain>` (so heißt er im
MX-Eintrag) und die Domain selbst. Die Datei als `/etc/tls_server.key`
ablegen und den Server neu starten:

- **Webserver**: zusätzlich **CTTPS auf Port 443**. Der Browser zeigt dann
  `cttps://shop.mc/` in der Adresszeile.
- **Mailserver**: zusätzlich **SMTPS 465** und **POP3S 995**. Das
  Mailprogramm zeigt `[TLS]` im Titel (`[offen]` = Server ohne TLS).
  Mailserver stellen sich untereinander zuerst per SMTPS zu.

Anders als bei AD, SMB und KI gibt es im Web und bei Mail auch Server ohne
TLS. Darum gilt dort:

| Adresse im Browser | Verhalten |
|---|---|
| `shop.mc/seite` | verschlüsselt, wenn der Server es kann, sonst Klartext |
| `cttps://shop.mc/` | nur verschlüsselt, sonst Fehler |
| `cttp://shop.mc/` | Klartext – außer der Server hatte schon einmal TLS |

Wer einmal mit gültigem Zertifikat geantwortet hat, steht in
**`/etc/tls_bekannt`** und wird von da an **nie mehr im Klartext**
verbunden (wie HSTS im echten Internet). Hat ein Server sein Zertifikat
dauerhaft verloren, seine Zeile dort löschen (`edit /etc/tls_bekannt`).

Zertifikatsfehler (fremde CA, falscher Name, abgelaufen, gesperrt) führen
**nie** zum Rückfall auf Klartext. Der Browser zeigt dann „Die Verbindung
ist nicht vertrauenswürdig“.

### Web und Mail ohne CA (TOFU)

Für eine kleine Basis ohne CA geht es auch einfacher, wie bei SSH: Der
Server erzeugt seinen Schlüssel selbst, die Clients merken ihn sich beim
ersten Kontakt.

```
tls_ca selbst /etc/tls_server.key shop.mc
```

Das zeigt einen **Fingerabdruck** (z. B. `3f9a 0c41 …`). Danach den
Server neu starten. Ein Computer **ohne** `/etc/tls_ca.pub` verbindet sich
dann verschlüsselt und merkt sich den Schlüssel in `/etc/tls_tofu`. Der
Browser zeigt beim ersten Besuch oben auf der Seite den Fingerabdruck:
mit dem am Server vergleichen. Ändert sich der Schlüssel später, lehnen
Browser und Mail die Verbindung ab (möglicher Mithörer).

| Befehl | Zweck |
|---|---|
| `tls_ca tofu` | gemerkte Server mit Fingerabdruck |
| `tls_ca vergessen shop.mc` | Schlüssel vergessen, nur wenn der Server wirklich neu eingerichtet ist |

Gilt für Web und Mail (auch auf Pocket-Computern, dort nie Klartext) und
für `update` über den Git-Spiegel. AD, Netzlaufwerke und KI brauchen
weiter die CA.

> **Risiko:** Den allerersten Kontakt kann ein Mithörer übernehmen – sein
> Schlüssel wird dann gemerkt. Im Funknetz hört jeder in Reichweite mit.
> Den Fingerabdruck deshalb mit dem am Server vergleichen. `update` merkt
> einen neuen Schlüssel des Spiegels nur, wenn du es von Hand startest,
> und zeigt den Fingerabdruck; beim Start des Computers nie. Sobald ein Computer `/etc/tls_ca.pub` hat, gilt
nur noch die CA, und selbst unterschriebene Server lehnt er ab.

### Zertifikat sperren

Ist ein Server-Schlüssel in falsche Hände geraten (Diskette verloren,
Server übernommen), sperrt die CA ihn:

```
tls_ca liste                        # Nr., Status, Namen
tls_ca sperren 3 Diskette verloren
```

Statt der Nr. gehen auch der Name (wenn er eindeutig ist) oder die
Schlüsseldatei. Die CA schreibt die neue **Sperrliste** nach
`/etc/tls_sperrliste` und auf eine eingelegte Diskette. Diese Datei auf
einen oder mehrere Server kopieren, die viele besuchen (Domain Controller,
Mailserver, Git-Spiegel), ebenfalls als `/etc/tls_sperrliste`.

- Clients bekommen die Liste dort beim nächsten Verbindungsaufbau
  automatisch mitgeschickt und lehnen den gesperrten Server ab. Als Server
  geben sie die Liste genauso weiter.
- Die Liste ist von der CA unterschrieben. Gefälschte, veränderte und
  ältere Listen werden ignoriert.
- Dem betroffenen Server danach ein neues Zertifikat ausstellen. Ein
  Server mit gesperrtem Zertifikat warnt beim Start.
- `tls_ca sperrliste` zeigt die Liste, `tls_ca sperrliste /disk/liste`
  kopiert sie.

### Messwerte

Gemessen im Emulator (CraftOS-PC), Test `tlsdienste`:

| Was | Zeit |
|---|---|
| Zufallsgenerator starten (einmal je Programm) | ca. 0,6 s |
| Handshake | ca. 40 ms |
| 3 Seiten über eine gehaltene Verbindung | ca. 9 ms |
| 8000 Zeichen über eine gehaltene Verbindung, TLS / Klartext | 42 / 9 ms |

Im Spiel ist alles deutlich langsamer: Lua läuft langsamer, und jedes
TCP-Segment (512 Byte) wartet auf seine Bestätigung. TLS verdoppelt die
Datenmenge (Hex-Kodierung). Browser und Mail halten Verbindungen deshalb
offen, damit nicht jede Seite einen neuen Handshake braucht. Der
Zufallsgenerator sammelt beim Start eine halbe Sekunde lang Entropie;
mit Cryptographic Accelerator entfällt das. Server starten ihn schon
beim Hochfahren.

## Firewall-Freigaben im Basis-Router

Nur nötig, wenn Clients aus **anderen** Standorten zugreifen sollen:

```
erlauben weiter tcp nach 10.1.1.10 port 389
erlauben weiter tcp nach 10.1.1.11 port 445
erlauben weiter tcp nach 10.1.1.12 port 8080
```

## Grenzen

- Operatoren und Spieler im Kreativmodus können Items (auch Karten) klonen.
- Wer Zugriff auf den DC-Computer hat, hat Zugriff auf alles – DC
  einsperren (Claim/Schutz des Servers nutzen).
- Eine Sperre wirkt bei einem Client erst, wenn er die neue Sperrliste hat
  (von einem Server, der sie schon hat, oder per Diskette). Schon offene
  Verbindungen laufen bis zum Schließen weiter.
- Die Sperrliste fasst bis zu 500 Einträge. Abgelaufene Zertifikate fallen
  beim nächsten Sperren heraus. Ist sie voll, lehnt `tls_ca sperren` mit
  „Sperrliste voll“ ab (eine längere Liste nähme kein Client an).
- TLS schützt gegen **Mithörer mit Ender-Modem** und gegen Angreifer, die
  sich im Netz als Server ausgeben. Es schützt **nicht gegen Server-Admins**
  und alle, die an die Dateien eines Computers kommen: Die Schlüssel liegen
  als Dateien im Weltordner.
- Der Zufall in CC ist nur **spieltauglich** (Zeitmessungen, mit
  Cryptographic Accelerator besser) – gut genug für das Spiel, nicht für
  echte Geheimnisse. Keine echten Passwörter im Spiel benutzen.
