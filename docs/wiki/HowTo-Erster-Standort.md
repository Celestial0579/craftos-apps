# HowTo: Erster Standort

Ziel: ein eigenes Netz in deiner Basis – Router, DNS, DHCP und ein paar
Clients. Danach kannst du den Standort ans [Backbone](HowTo-Backbone) hängen.

Beispiel: **Standort 1** (`10.1.0.0/24`). Für deinen Standort `1` durch
deine Nummer aus der [Vergabeliste](Netzplan#vergabeliste) ersetzen.

```
      Kabelnetz 10.1.0.0/24  (Wired Modems + Networking Cable)
  ────┬───────────┬───────────┬───────────┬──────────────
      │           │           │           │
   Router      DHCP        DNS         Clients (DHCP)
  10.1.0.1    10.1.0.3    10.1.0.53   10.1.0.100 …
```

## 1. Hardware

| Gerät | Block | Modem |
|---|---|---|
| Basis-Router | Computer | 1× Kabel (Haus-Netz), später 1× Ender (Backbone) |
| DHCP-Server | Computer | 1× Kabel |
| DNS-Server (optional) | Computer | 1× Kabel |
| Clients | Computer / Erweiterter Computer | 1× Kabel |

Alle Kabel-Modems mit **Networking Cable** verbinden und mit Rechtsklick
**einschalten** (das Modem leuchtet rot).

> **Ein Netzwerkprogramm pro Computer.** DNS und DHCP also auf getrennte
> Computer – sie lassen sich nicht auf einem Rechner zusammenlegen.

## 2. Software auf jedes Gerät

```
wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
/Apps/update
```

Dann je nach Rolle (oder beim ersten Start die Vorschläge annehmen):

| Rolle | Pakete |
|---|---|
| Router | `update installiere router` |
| DNS / DHCP | `update installiere dnsserver` bzw. `dhcpserver` |
| Client | `update installiere browser mail desktop` |

`update liste` zeigt die genauen Paketnamen.

## 3. Router

```
netzassistent
```

→ **Router**

1. Für das Kabel-Modem: IP `10.1.0.1`, Maske `255.255.255.0`.
   Andere Modems leer lassen (sie werden nicht benutzt).
2. **Automatisches Routing?** → *Ja*, AS-Nummer **`65001`**
   (Standort N → `65000 + N`). Auch wenn noch kein Backbone da ist –
   dann ist später nichts mehr zu tun.
3. Gateway leer, DNS `10.1.0.53` (oder `10.0.0.53`, sobald das Backbone steht).
4. **Firewall mit Grundschutz?** → *Ja*, innen = Kabel-Modem.
5. Neu starten. Der Router läuft ab jetzt automatisch.

## 4. DNS-Server (`10.1.0.53`)

`netzassistent` → **DNS-Server**

- Feste Adresse `10.1.0.53`, Maske `255.255.255.0`, Gateway `10.1.0.1`.
- **Weiter-DNS**: leer, solange es kein Backbone gibt. Später `10.0.0.53`
  (Root-DNS) – dann fragt dein DNS alles, was er nicht kennt, dort nach.

Ohne eigenen DNS kannst du auch direkt den Root-DNS `10.0.0.53` benutzen,
sobald das Backbone steht.

## 5. DHCP-Server (`10.1.0.3`)

`netzassistent` → **DHCP-Server**

- Feste Adresse `10.1.0.3`, Gateway `10.1.0.1`.
- Bereich `10.1.0.100` – `10.1.0.199`.
- Gateway für Clients `10.1.0.1`, DNS für Clients `10.1.0.53`.

Jeder Computer bekommt immer dieselbe Adresse (nach Computer-ID).

## 6. Clients

`netzassistent` → **Benutzer-Computer** → *Adresse per DHCP: Ja*

Prüfen mit `netzassistent` → **Verbindung testen** oder:

```
netzwerk status
netzwerk ping 10.1.0.1
```

## 7. Server mit fester Adresse

Server (Web, Mail, AD …) bekommen **feste** Adressen aus `.10`–`.99` bzw.
`10.1.1.0/24`. Damit sie von außen erreichbar sind, im Router eine Freigabe
eintragen – siehe [HowTo: Dienste](HowTo-Dienste#firewall-freigaben).

## Weiter

→ [HowTo: Standort anbinden](HowTo-Standort-anbinden)
