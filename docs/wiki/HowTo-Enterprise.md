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

## 3. Desktops

```
update installiere desktop smb-client smartcard ai-client
netzassistent          # -> Enterprise-Client
desktop
```

Der Desktop startet mit einem Login-Bildschirm (nicht mit Strg+T zu
umgehen). Nach dem Login: `/net` im Dateimanager, Gruppenrichtlinien
werden angewendet, die Einstellungen wandern mit (Roaming Profile).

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
