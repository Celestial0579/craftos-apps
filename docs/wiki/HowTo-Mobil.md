# HowTo: Unterwegs mit dem Pocket-Computer

Mit einem Pocket-Computer und einem Funk- oder Endermodem bist du auch
unterwegs im Haus-Netz: anmelden (AD), Netzlaufwerke lesen, die KI fragen.
Gehst du von einer Basis zur nächsten, wechselt der Pocket-Computer selbst
zum nächsten Funk-Zugangspunkt und holt sich dort eine neue Adresse.

## Was du brauchst

| Teil | Wofür |
|---|---|
| **Funk-Zugangspunkt** je Standort | Computer mit **Kabelmodem** ins Haus-Netz und **Funk- oder Endermodem** für die Pocket-Computer. Programm `zugangspunkt` |
| **DHCP-Server** im Haus-Netz | verteilt die Adressen, auch an Pocket-Computer ([Erster Standort](HowTo-Erster-Standort)) |
| **Pocket-Computer** (am besten erweitert: Farbe und Antippen) | mit Funk- oder Endermodem, Paket `mobil` |

Der Zugangspunkt braucht selbst keine Adresse – er reicht nur weiter, wie ein
WLAN-Access-Point.

## Reichweite: Funk- oder Endermodem?

- **Funkmodem**: 64 Blöcke (in großer Höhe mehr). Gut für Basen, die man zu
  Fuß abdeckt; zwischen zwei Basen gibt es eine Funklücke.
- **Endermodem**: überall, auch in anderen Dimensionen.
- CC: Tweaked rechnet die Reichweite für beide Seiten mit dem *größeren* Wert,
  und Endermodems hören alles. Ein Zugangspunkt **mit Endermodem** versorgt
  deshalb auch Pocket-Computer mit **einfachem Funkmodem** überall. Ein
  teures Endermodem am Zugangspunkt genügt also für alle. *(Bitte im Spiel
  einmal bestätigen.)*
- Hört ein Pocket-Computer mehrere Zugangspunkte, nimmt er den nächsten und
  bleibt dabei, bis ein anderer deutlich (16 Blöcke) näher ist.

## Zugangspunkt einrichten

1. Computer aufstellen, ein Kabelmodem ans Netzwerkkabel des Haus-Netzes,
   ein Funk- oder Endermodem an eine andere Seite.
2. Updater starten und das Paket **zugangspunkt** wählen:
   ```
   /Apps/update
   ```
3. Mit Namen starten (der Name erscheint auf dem Pocket-Computer):
   ```
   zugangspunkt Basis 1 Halle
   ```
4. Autostart: in `startup.lua`
   ```lua
   shell.run("/Apps/zugangspunkt.lua")
   ```

Der Bildschirm zeigt angemeldete Pocket-Computer und die weitergereichten
Frames. Die Seiten der Modems findet er selbst; wer will, trägt sie in
`/etc/zugangspunkt.cfg` ein (`kabel = "bottom"`, `funk = "top"`).

## Pocket-Computer einrichten

1. Funk- oder Endermodem auf den Pocket-Computer setzen (im Crafting-Feld
   kombinieren).
2. `/Apps/update` → Paket **mobil** (bringt Netzwerk, Anmeldung,
   Netzlaufwerke und KI-Client mit).
3. `mobil` starten. Die Startseite zeigt Netz, Adresse und Konto:

| Taste | |
|---|---|
| `1` | Anmelden / Abmelden (AD-Konto wie am Desktop) |
| `2` | Dateien: Netzlaufwerke unter `/net`, Textdateien ansehen |
| `3` | KI fragen |
| `4` | Zugangspunkte: alle hörbaren, einen **bevorzugen** (`A` = wieder automatisch) |
| `5` | Modem tauschen: Funk- gegen Endermodem aus dem Inventar |
| `0` | Beenden |

Auf dem erweiterten Pocket-Computer geht alles auch durch Antippen.

## Was beim Wechsel passiert

1. Jeder Zugangspunkt sendet alle 2 Sekunden eine Bake mit seinem Namen.
2. Bleibt die Bake 7 Sekunden aus, gilt er als außer Reichweite; der
   Pocket-Computer meldet sich beim nächsten an.
3. Am neuen Standort gibt es per DHCP eine neue Adresse.
4. Die **Anmeldung bleibt erhalten**, Netzlaufwerke verbinden sich beim
   nächsten Zugriff neu. Programme, die du aus `mobil` startest, benutzen
   dieselbe Verbindung.

Ohne Empfang zeigt die Startseite „kein Empfang“ – dann näher heran oder
Endermodem einsetzen.

## Sicherheit: Funk kann man mithören

Jeder mit einem Funkmodem in Reichweite – mit Endermodem überall – kann den
Verkehr mitlesen und sich ohne Schlüssel auch selbst beim Zugangspunkt
anmelden (das Funknetz ist dann offen wie ein offenes WLAN; die Dienste
schützen sich über die AD-Anmeldung). Das Passwort selbst wird nie übertragen
(die Anmeldung arbeitet mit Challenge und Antwort), **Sitzungs-Token und
Dateiinhalte aber schon**. Deshalb für die Enterprise-Dienste unbedingt
[TLS einschalten](HowTo-Enterprise) und die Datei `/etc/tls_ca.pub` auch auf
den Pocket-Computer legen – fehlt sie, warnt die Startseite „Ohne TLS: Funk
mithoerbar“. Der Test `mobile` prüft beides: kein Passwort in der Luft, ohne
TLS aber Token und Dateiinhalt lesbar.

- Der Zugangspunkt reicht nur Frames angemeldeter Pocket-Computer weiter und
  nimmt keine Computer-ID an, die schon am Kabel sendet – so kann sich niemand
  per Funk als Server ausgeben und dessen Verkehr abgreifen.
- **Schlüssel (optional):** `schluessel = "…"` in `/etc/zugangspunkt.cfg` und derselbe in `/etc/mobil.cfg` (oder je Zugangspunkt `schluessel = { ["Halle"] = "…" }`, danach `mobil` neu starten) – dann kommt nur rein, wer ihn kennt; mitlesen kann man trotzdem.

## Fehlersuche

| Anzeige | Ursache |
|---|---|
| kein Modem | Funk- oder Endermodem fehlt am Pocket-Computer |
| kein Empfang | kein Zugangspunkt in Reichweite (läuft `zugangspunkt`? Funkmodem am Zugangspunkt?) |
| keine Adresse | Zugangspunkt hörbar, aber kein DHCP-Server in seinem Haus-Netz (Kabelmodem am richtigen Kabel?) |
| Schluessel fehlt / abgelehnt | Zugangspunkt mit Schlüssel: in `/etc/mobil.cfg` fehlt er oder ist falsch (Grund steht unten auf der Startseite) |
| Anmelden: „Name unbekannt“ | DNS-Server kennt den DC nicht – DC nach dem DNS-Server neu starten |
