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
| **TLS** für die Dienste | **Pflicht** für Pocket-Computer: Server mit Zertifikat, auf dem Pocket der CA-Schlüssel `/etc/tls_ca.pub` ([TLS einrichten](HowTo-Enterprise)) |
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
Frames, dazu „Nur TLS – Klartext verworfen“ (siehe [Sicherheit](#sicherheit-funk-kann-man-mithören)).
Die Seiten der Modems findet er selbst; wer will, trägt sie in
`/etc/zugangspunkt.cfg` ein (`kabel = "bottom"`, `funk = "top"`).

**Mehrere Zugangspunkte an einem Kabel** immer gemeinsam aktualisieren und
neu starten: Ein Zugangspunkt mit älterer Version lässt seine
Pocket-Computer für einen neuen wie Geräte am Kabel aussehen. Der neue lehnt
sie dann ab („ID am Kabel belegt“) – bis er selbst neu gestartet wird, auch
wenn der alte inzwischen aktualisiert ist.

## Pocket-Computer einrichten

1. Funk- oder Endermodem auf den Pocket-Computer setzen (im Crafting-Feld
   kombinieren).
2. `/Apps/update` → Paket **mobil** (bringt Netzwerk, Anmeldung,
   Netzlaufwerke und KI-Client mit).
3. **CA-Schlüssel eintragen** (ohne ihn verbindet sich der Pocket-Computer
   mit keinem Dienst):
   - Am CA-Computer den Schlüssel anzeigen – 64 Zeichen aus 0–9 und a–f:
     ```
     tls_ca zeigen
     ```
     (Auf jedem anderen Computer mit TLS steht derselbe Schlüssel in
     `/etc/tls_ca.pub`.)
   - Auf dem Pocket-Computer die Datei anlegen, den Schlüssel abtippen und
     speichern (Strg → Save):
     ```
     edit /etc/tls_ca.pub
     ```
   - Vertippt? Fehlt ein Zeichen, meldet die Startseite „tls_ca.pub
     ungueltig“. Ist eins falsch, scheitert die Anmeldung mit „Zertifikat
     nicht von der CA“ – dann Zeichen für Zeichen vergleichen.
4. `mobil` starten. Die Startseite zeigt Netz, Adresse und Konto:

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
schützen sich über die AD-Anmeldung). Ohne Verschlüsselung lägen
Sitzungs-Token und Dateiinhalte offen in der Luft. Deshalb ist **TLS für
Pocket-Computer Pflicht**:

- Ohne `/etc/tls_ca.pub` verbindet sich der Pocket-Computer mit keinem
  Dienst (AD, Dateien, KI) – auch nicht im Klartext. Browser und Mail
  gehen ohne CA verschlüsselt per TOFU (Schlüssel beim ersten Kontakt
  merken, [HowTo-Enterprise](HowTo-Enterprise)), nie im Klartext. Risiko:
  Im Funk kann jeder in Reichweite den ersten Kontakt abfangen – den
  Fingerabdruck vergleichen. Die Startseite zeigt rot „TLS fehlt:
  tls_ca.pub“, Anmelden, Dateien und KI sagen, was fehlt und wie du den
  Schlüssel bekommst ([oben](#pocket-computer-einrichten)).
- Die Server brauchen ein Zertifikat deiner CA ([TLS
  einrichten](HowTo-Enterprise)). Ein Server mit fremdem oder gefälschtem
  Zertifikat wird abgelehnt.
- In die Luft gehen nur Adressauflösung (ARP), ping, DNS, DHCP und
  TLS-Verbindungen. Will ein Programm ohne TLS senden (etwa Browser oder Mail
  gegen einen Server ohne TLS), bleiben die Daten auf dem Pocket-Computer –
  unten auf der Startseite steht dann „Klartext gesperrt: nur TLS“.
- Der Zugangspunkt prüft dasselbe in beide Richtungen: Klartext von einem
  Pocket-Computer ins Haus-Netz und von einem Server an einen
  Pocket-Computer reicht er nicht weiter.

Der Test `mobile` prüft das: ohne CA-Datei keine Verbindung, fremde CA und
eine in der Luft gefälschte Unterschrift werden abgelehnt, mit TLS sind
Passwort, Token und Dateiinhalt nicht mitzulesen, Klartext kommt weder vom
Pocket-Computer noch durch den Zugangspunkt.

### Port-Sicherheit und Schlüssel am Zugangspunkt

- Der Zugangspunkt reicht nur Frames angemeldeter Pocket-Computer weiter und
  nimmt keine Computer-ID an, die er schon am Kabel hat senden sehen; taucht
  eine angemeldete ID später am Kabel auf, fliegt sie raus. Das erschwert es,
  sich per Funk als Server auszugeben und dessen Verkehr abzugreifen.
  **Lücke:** Ein Server, der seit dem Start des Zugangspunkts noch nichts
  gesendet hat, ist ihm unbekannt – bis zu seinem ersten Frame am Kabel kann
  jemand dessen ID per Funk belegen.
- **Schlüssel (optional):** `schluessel = "…"` in `/etc/zugangspunkt.cfg` und
  derselbe in `/etc/mobil.cfg` (oder je Zugangspunkt
  `schluessel = { ["Halle"] = "…" }`, danach `mobil` neu starten).
  - Der Schlüssel steht **in Anführungszeichen** und ist nicht leer. Steht
    dort etwas anderes – eine Zahl (`schluessel = 1234`), `false`, ein leerer
    Text (`""`) –, startet der Zugangspunkt nicht und sagt, warum. Ohne
    Schlüssel die Zeile ganz weglassen.
  - Nimm **mindestens 16 zufällige Zeichen**, kein Wort und keine kurze Zahl:
    Wer eine einzige Anmeldung mithört, kann den Schlüssel danach auf seinem
    eigenen Rechner beliebig oft durchprobieren.
  - Der Schlüssel entscheidet nur, wer sich **neu anmelden** darf.
    Nachrichten eines schon angemeldeten Pocket-Computers prüft der
    Zugangspunkt nicht: Wer mithört, kann unter dessen Computer-ID ins
    Haus-Netz senden. Den Inhalt schützt allein TLS.
  - Gegen Störungen hilft er nicht: Ein Fremder in Funkreichweite kann einen
    Pocket-Computer ohne den Schlüssel mit einer einzigen Nachricht
    30 Sekunden lang vom Zugangspunkt trennen, mit einer Nachricht alle
    30 Sekunden auf Dauer. Auch ein falscher Zugangspunkt mit dem Namen des
    echten ist möglich, weil Baken und Antworten nicht unterschrieben sind.
  - Mithören kann man trotzdem – lesbar ist dank TLS aber nichts.

## Fehlersuche

| Anzeige | Ursache |
|---|---|
| kein Modem | Funk- oder Endermodem fehlt am Pocket-Computer |
| kein Empfang | kein Zugangspunkt in Reichweite (läuft `zugangspunkt`? Funkmodem am Zugangspunkt?) |
| keine Adresse | Zugangspunkt hörbar, aber kein DHCP-Server in seinem Haus-Netz (Kabelmodem am richtigen Kabel?) |
| Schluessel fehlt / abgelehnt | Zugangspunkt mit Schlüssel: in `/etc/mobil.cfg` fehlt er oder ist falsch (Grund steht unten auf der Startseite) |
| Abgelehnt: „ID am Kabel belegt“ | ein Zugangspunkt älterer Version am selben Kabel – alle Zugangspunkte dieses Kabels aktualisieren und neu starten; kommt es danach wieder, stört jemand in Funkreichweite ([Schlüssel](#port-sicherheit-und-schlüssel-am-zugangspunkt)) |
| Zugangspunkt startet nicht: „schluessel … muss ein Text in Anfuehrungszeichen sein“ | in `/etc/zugangspunkt.cfg` steht der Schlüssel ohne Anführungszeichen (z. B. `schluessel = 1234`), als `false` oder leer (`""`) – als nicht leeren Text eintragen: `schluessel = "…"`, oder die Zeile weglassen (offen) |
| TLS fehlt: tls_ca.pub | CA-Schlüssel fehlt – eintragen wie unter [Pocket-Computer einrichten](#pocket-computer-einrichten) |
| tls_ca.pub ungueltig | die Datei enthält nicht genau die 64 Zeichen des Schlüssels (vertippt, Zeichen fehlt) |
| Anmelden: „TLS: Zertifikat nicht von der CA“ | Schlüssel stammt von einer anderen CA oder ist vertippt – oder jemand in Funkreichweite fälscht Antworten |
| „Klartext gesperrt: nur TLS“ | ein Programm wollte ohne TLS senden; der Funk-Filter hat es aufgehalten |
| Anmelden: „Name unbekannt“ | DNS-Server kennt den DC nicht – DC nach dem DNS-Server neu starten |
