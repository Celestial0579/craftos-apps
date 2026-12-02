# Radio im Spiel

Ein Sender verteilt Musik und Durchsagen über das eigene Netz (ipstack) an
beliebig viele Empfänger. Alle Empfänger spielen **zeitgleich** auf allen
angeschlossenen Lautsprechern. Die Musik kommt von der Radio-Brücke
(z. B. Music Assistant), aus einer DFPWM-Datei oder als Testton.

```
Music Assistant ──Snapcast──► Radio-Brücke ──WebSocket──► Sender (radio sender)
                                                              │ UDP 5300, Rundsendung
                         Pult (radio durchsage) ──UDP 5301──► │
                                                              ▼
                                Empfänger (radio empfaenger) ──► Lautsprecher, Monitore
```

Audio ist überall **DFPWM 48 kHz mono** (`cc.audio.dfpwm`), das sind
6 KB/s je Strom.

## Einrichten

Paket holen (bringt `netz-basis` mit), Netzwerk wie gewohnt mit
`netzassistent` einrichten:

```
update installiere radio
update installiere ent-krypto      -- nur für Durchsagen über das Netz
radio einrichten
```

Der Assistent fragt Rolle, Kanal, Name, Brücke, Schlüssel und legt auf
Wunsch einen Autostart an (`/startup/50_radio.lua`). Alles steht in
`/etc/radio.cfg` auf dem Computer – **nie ins Repo**:

```lua
{
  rolle = "sender",                -- oder "empfaenger"
  kanal = 1,                       -- mehrere Sender: verschiedene Kanaele
  name = "Radio Nord",
  bruecke = "ws://<bruecken-adresse>:<port>/radio",
  token = "<bruecken-schluessel>",
  schluessel = "<durchsage-schluessel>",   -- mind. 16 Zeichen, auf Sender und Pult gleich
  ziele = { "255.255.255.255" },   -- Rundsendeziele (siehe unten)
  lautstaerke = 1,                 -- Empfaenger: 0..3
  durchsageLautstaerke = 1,        -- Sender: 0..3
}
```

| Aufruf | Wirkung |
|---|---|
| `radio` | startet die eingerichtete Rolle (ohne Einstellungen: Assistent) |
| `radio sender [bruecke\|datei <pfad>\|ton\|keine]` | Sender mit Quelle; `D` = Durchsage, `Q` = Ende |
| `radio empfaenger [kanal]` | Empfänger; `+`/`-` = Lautstärke, `Q` = Ende |
| `radio durchsage [--datei <pfad.dfpwm>] <text>` | Gong + Text (am Sender auch mit Ansage-Datei) |
| `radio status` | Einstellungen, Geheimnisse verdeckt |

**Lautsprecher** dürfen direkt am Computer oder über Kabelmodems hängen –
ein Empfänger bespielt alle. **Monitore** am Empfänger zeigen Sender, Titel
und Durchsagen groß an. Hat der Sender selbst Lautsprecher, spielt er mit.

**Mehrere Netze:** `255.255.255.255` erreicht nur das eigene Netz. Für
weitere Netze deren gerichtete Rundsendeadresse eintragen (z. B.
`10.0.2.255`); Router leiten sie weiter.

## Durchsagen

- Am Sender: Taste `D` oder `radio durchsage <text>` (anderer Tab, Desktop).
  Mit `--datei` folgt dem Gong eine Ansage aus einer DFPWM-Datei (max. 2 min).
- Vom Pult über das Netz: `radio durchsage <text>`. Braucht das Paket
  `ent-krypto` und denselben `schluessel` wie der Sender. Der Auftrag ist
  mit HMAC-SHA256 signiert, hat einen Zeitstempel (±30 s) und einen
  Einmalwert; Wiederholungen, falscher Schlüssel und fremder Kanal werden
  abgelehnt, ebenso Texte mit Steuerzeichen. Ohne `schluessel` nimmt der
  Sender keine Netz-Durchsagen an.
- Der Schlüssel braucht mindestens 16 Zeichen. `radio einrichten` erzeugt
  mit der Eingabe `neu` einen zufälligen (32 Hex-Zeichen) und zeigt ihn
  genau einmal an; am Pult denselben eingeben. Sicherer Zufall kommt vom
  Cryptographic Accelerator, falls angeschlossen.
- Der Gong läuft als Audio im Strom mit (alle hören ihn gleichzeitig). Bei
  der Brücke als Quelle läuft die Musik darunter weiter, sie wird für die
  Dauer der Durchsage übersprungen statt gestaut.
- Durchsagen aus Music Assistant (TTS) kommen als normales Audio über die
  Brücke.

## Gleichlauf

Alle Computer eines Servers sehen dieselbe Uhr (`os.epoch("utc")`). Der
Sender legt für jeden Block (0,5 s) eine Spielzeit fest und schickt ihn
1,5 s vorher als Rundsendung. Jeder Empfänger startet alle Lautsprecher mit
**einem** Zeitgeber genau zur Spielzeit desselben Blocks und füttert sie
danach so, wie CC: Tweaked puffert (ein Block wartet, der nächste geht los,
wenn dem Spieler weniger als 0,5 s bleiben). Dadurch laufen alle
Lautsprecher im selben Takt, egal wann ein Empfänger dazukommt.

- Fehlende Blöcke (bis 3) werden mit Stille überbrückt, damit der Takt bleibt.
- Kommt nichts mehr, beendet der Sender den Lauf (`ende`); die Empfänger
  spielen zu Ende und warten. Der nächste Lauf beginnt nach 2 s Puffer.
- Läuft ein Lautsprecher leer (Rechner hing), setzt der Empfänger ihn beim
  nächsten passenden Block wieder an.

## Protokoll

UDP über ipstack, Port **5300** (Sender → Empfänger, Rundsendung) und
**5301** (Pult → Sender). Jede Nachricht ist eine Lua-Tabelle mit
`radio = 1` (Protokollversion) und `k = <kanal>`.

| `typ` | Felder | Bedeutung |
|---|---|---|
| `block` | `lauf`, `seq`, `zeit`, `daten`, `lst` | 3000 Byte DFPWM (0,5 s); `zeit` = Spielzeit (ms, `os.epoch("utc")`); `lst` = Lautstärke 0..3 |
| `ende` | `lauf`, `seq` | Lauf endet vor Block `seq` |
| `info` | `name`, `titel`, `kuenstler`, `album`, `status`, `lst`, `stumm`, `verbunden` | alle 2 s und bei Änderungen |
| `durchsage` | `text`, `zeit`, `dauer` | Text ab `zeit` für `dauer` ms (+5 s) anzeigen |
| `auftrag` (5301) | `zeit`, `nonce`, `text`, `mac` | Durchsage vom Pult, `mac` = HMAC-SHA256 |
| `quittung` (5301) | `nonce`, `ok`, `fehler` | Antwort des Senders |

`lauf` wechselt bei jedem Neustart des Stroms; Empfänger verwerfen Pakete
alter Läufe. Unbekannte oder kaputte Pakete werden ignoriert.

## Brücke (WebSocket)

Der Sender verbindet sich als WebSocket-Client mit der Adresse aus
`/etc/radio.cfg` und schickt `Authorization: Bearer <token>`. Bricht die
Verbindung ab, versucht er es nach 2, 4, 8 … (höchstens 60) Sekunden wieder.

Brücke → Sender:

- **Binär:** DFPWM 48 kHz mono, am besten genau 3000 Byte je Nachricht
  (0,5 s), im Echtzeit-Takt. Nach dem Verbinden darf ein Vorrat von ein
  paar Sekunden auf einmal kommen; mehr als 8 s Vorrat verwirft der Sender
  (älteste zuerst).
- **Text (JSON):**
  - `{"typ":"hallo","name":"...","format":"dfpwm","protokoll":1}`
  - `{"typ":"titel","titel":"...","kuenstler":"..." oder [...],"album":"..."}`
  - `{"typ":"lautstaerke","prozent":0..100,"stumm":false}`
  - `{"typ":"status","spielt":true}` – auch als Lebenszeichen, mindestens
    alle 5 s, wenn kein Audio fließt (nach 20 s Stille verbindet der Sender neu)
  - `{"typ":"fehler","text":"..."}` – der Sender zeigt „Bruecke: …“, bis
    `{"typ":"status","spielt":true}` kommt oder er neu verbindet

Sender → Brücke:

- `{"typ":"hallo","protokoll":1,"rolle":"sender","name":"...","version":"1.0"}`
- `{"typ":"stand","puffer":<Blöcke im Eingang>}` alle 2 s – damit kann die
  Brücke ihren Takt nachführen.

Die Brücke selbst (Snapcast-Client für Music Assistant, Umwandlung nach
DFPWM) liegt nicht in diesem Repo.

## Freigabe im Server

Im Spiel ist HTTP/WebSocket nur zu freigegebenen Adressen erlaubt, private
Netze sind gesperrt (`$private`). Für die Brücke braucht es in
`computercraft-server.toml` eine gezielte Ausnahme. Regeln gelten **in
Reihenfolge, die erste passende gewinnt** – die Ausnahme muss also **vor**
der Sperre von `$private` stehen:

```toml
[[http.rules]]
    host = "<bruecken-adresse>"
    port = <bruecken-port>
    action = "allow"
    max_websocket_message = 131072

[[http.rules]]
    host = "$private"
    action = "deny"
```

Nur genau die Brücke freigeben (Adresse und Port), keine ganzen Netze.

## Grenzen

- Der Radio-Strom ist nicht signiert: Jeder Computer im Spielnetz kann
  Musik, Titel und Durchsagetexte an alle Empfänger einspeisen oder den
  laufenden Strom übernehmen. Der Schlüssel schützt nur das Auslösen einer
  Durchsage vom Pult aus; auch die Quittung an das Pult ist nicht signiert.
  Damit eingespeiste Blöcke keinen Speicher füllen, nimmt ein Empfänger nur
  Blöcke an, die höchstens 5 s im Voraus spielen, hält höchstens 64 Blöcke
  vor und merkt sich höchstens 64 beendete Läufe.
- Die Tests laufen in CraftOS-PC mit einer Lautsprecher-Attrappe, die das
  Puffern von CC: Tweaked nachbildet (CraftOS-PC spielt Audio anders ab).
  Klang und Gleichlauf einmal im Spiel prüfen.
- DFPWM klingt nach Mittelwelle – für Musik im Spiel genügt es.
- Nur eigene oder lizenzierte Quellen senden.
