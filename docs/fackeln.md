# Fackeln – Licht-Turtle

`fackeln.lua` leuchtet ein Gebiet so aus, dass dort keine Monster mehr
spawnen. Die Turtle erkundet das Gebiet selbst, rechnet das Blocklicht aus,
sucht die dunklen Stellen und setzt dann möglichst wenige Fackeln (oder
Laternen). Sie baut dabei nie etwas ab und kommt immer zum Start zurück.

Paket: `update installiere fackeln` (Dateien `fackeln.lua` und
`fackeln_kern.lua`, beide in `/Apps`).

## Was man braucht

| Was | Wofür |
|---|---|
| eine Turtle (ohne Werkzeug) | – |
| Fackeln oder Laternen | im Inventar oder in einer Truhe am Start |
| Brennstoff (Kohle, Holzkohle …) | im Inventar oder in einer Truhe am Start |
| Geo Scanner als Upgrade (optional) | schnelles Erkunden, eindeutige Blickrichtung nach einem Neustart |
| Environment Detector als Upgrade (optional) | misst das echte Licht, erkennt die Dimension (Nether) |

Truhen dürfen direkt neben, über oder unter dem Startplatz stehen. Die
Turtle holt daraus Brennstoff und Lichter nach, wenn sie leer wird.

## Aufstellen

```
  von oben:

  [Truhe][Turtle ->] . . . . . . .     <laenge> nach vorn
                     . . . . . . .
                     . . . . . . .     <breite> nach rechts
```

Die Turtle steht in einer Ecke des Gebiets und schaut nach vorn. Bei
`flaeche` reicht das Gebiet `<laenge>` Blöcke nach vorn und `<breite>`
Blöcke nach rechts, in der Höhe 3 Blöcke über und unter dem Start
(`hoehe=N`). Bei `hoehle` ist es eine Kugel mit dem Radius um den Start.

## Aufrufe

| Aufruf | Wirkung |
|---|---|
| `fackeln flaeche <breite> <laenge> [optionen]` | Rechteck ab der Turtle ausleuchten (bis 64 × 64) |
| `fackeln hoehle <radius> [optionen]` | alles im Umkreis ausleuchten (Radius bis 24), z. B. eine Höhle |
| `fackeln plan flaeche …` / `fackeln plan hoehle …` | nur erkunden und rechnen, nichts setzen (Probelauf) |
| `fackeln setzen [ja]` | den gespeicherten Plan setzen |
| `fackeln` | angefangenen Auftrag fortsetzen |
| `fackeln status` | Phase, gesetzte Lichter, Position |
| `fackeln heim` | Auftrag beenden und zum Start fahren |
| `fackeln abbrechen [ja]` | Auftrag verwerfen, die Turtle bleibt stehen |
| `fackeln zuhause` | „ich habe die Turtle von Hand an den Start gestellt“ |

| Option | Bedeutung |
|---|---|
| `ziel=N` | Mindest-Blocklicht an jeder Spawnstelle (Standard 1, im Nether 8) |
| `licht=fackel` | `fackel`, `laterne`, `seelenfackel` oder `seelenlaterne` |
| `hoehe=N` | so weit über und unter dem Start wird gesucht (Standard 3, nur `flaeche`) |
| `ersetzen` | Gras, Blumen und Schneeschichten dürfen durch ein Licht ersetzt werden |
| `messen=aus` | Environment Detector nicht benutzen |
| `ja` | ohne Rückfrage loslegen |

Beispiele:

```
fackeln flaeche 20 30
fackeln hoehle 16 licht=laterne
fackeln plan flaeche 40 40
fackeln setzen
```

## Wie sie vorgeht

1. **Erkunden.** Mit Geo Scanner scannt sie alle paar Blöcke einen Würfel
   mit Radius 8 (kostenlos, alle 2 s möglich). Ohne Scanner tastet sie sich
   mit `inspect` über den Boden. Sie fährt nur durch Luft – nie in Gras,
   Wasser oder Schnee, weil eine Turtle solche Blöcke beim Hineinfahren
   zerstören würde.
2. **Licht rechnen.** Das Blocklicht wird wie in Minecraft ausgebreitet:
   jede Lichtquelle (Fackel, Laterne, Lava, Glowstone, Seelaterne …) mit
   ihrem Wert, je Block eine Stufe weniger, dichte Blöcke halten es auf.
   Unbekannte Blöcke lassen kein Licht durch; Lichter, die man ausschalten
   kann (Redstone-Lampe, Kerze, Lagerfeuer), zählen als 0.
3. **Messen.** Mit Environment Detector misst sie unterwegs das echte
   Licht und nimmt es als Grundlage dazu. Der Bericht zeigt, wie gut
   Rechnung und Messung übereinstimmen.
4. **Spawnstellen finden.** Eine Stelle ist gefährlich, wenn dort ein
   Monster stehen kann (Boden, auf dem Monster spawnen; die Stelle selbst
   und darüber frei) und das Licht unter dem Ziel liegt.
5. **Optimal verteilen.** Für jeden möglichen Platz (Fackel auf dem Boden
   oder an einer Wand, Laterne auf dem Boden oder an der Decke) wird
   berechnet, welche dunklen Stellen er ausleuchten würde. Gesucht ist die
   kleinste Auswahl, die alles abdeckt:
   - auf freier Fläche ein Rautengitter: eine Fackel (Licht 14) leuchtet
     bis 13 Schritte weit; die Rauten pflastern den Boden lückenlos mit
     einer Fackel je 365 Blöcke,
   - in Räumen und Höhlen eine Mengenüberdeckung (gierig, dann werden
     überflüssige Lichter gestrichen und Paare getauscht, solange es
     weniger werden).

   Der Bericht nennt dazu eine untere Schranke – weniger Lichter kann es
   nicht geben.
6. **Setzen.** Sie fährt die Plätze auf kurzen Wegen ab und setzt die
   Lichter. Geht ein Platz nicht (geschütztes Gebiet, etwas im Weg), merkt
   sie sich das, rechnet neu und versucht es anders (bis zu 4 Runden).
7. **Heimkehr.** Zurück zum Start, Blick wie am Anfang, Bericht in
   `/var/fackeln/bericht.txt`.

## Sicherheit

- **Baut nie etwas ab.** Vor jedem Schritt prüft sie mit `inspect`, dass
  das Feld wirklich leer ist. Mit `ersetzen` darf sie Gras, Blumen und
  Schneeschichten durch ein Licht ersetzen – sonst nichts.
- **Brennstoff:** vor jedem Schritt muss der Heimweg plus Reserve drin
  sein. Sonst fährt sie heim, tankt aus den Truhen und macht weiter; gibt
  es nichts, wartet sie (Kohle ins Inventar legen; `q` beendet das Warten).
- **Lichter:** werden gezählt. Sind sie alle, fährt sie heim und holt
  Nachschub aus den Truhen oder wartet.
- **Geschützte Gebiete** (Claims, Spawnschutz): ein Platz, an dem das Setzen
  scheitert, wird samt Umgebung übersprungen und im Bericht gezählt.
- **Neustart, Chunk entladen:** Auftrag, Karte und Position liegen in
  `/var/fackeln`, der Autostart in `/startup/60_fackeln.lua`. Nach einem
  Neustart wartet sie 5 s (Taste = anhalten) und macht weiter. Ob der
  letzte Schritt noch geklappt hat, erkennt sie am Brennstoffstand (bei
  unbegrenztem Brennstoff geht das nicht, dann bleiben zwei mögliche
  Stellen). War sie gerade beim Drehen, bleiben zwei mögliche
  Blickrichtungen: Mit Geo Scanner ist das sofort geklärt. Ohne Scanner
  tastet sie die Umgebung ab und fährt notfalls ein Stück (höchstens 64
  Schritte, nur durch Luft) zu einer Stelle, an der sich die Möglichkeiten
  laut ihrer Karte unterscheiden – etwa eine Wand, ein Baum oder die Truhe.
  Danach fährt sie über bekannte Wege ins Gebiet zurück. Ist die Lage
  trotzdem nicht eindeutig, hält sie an und bittet, die Turtle von Hand an
  den Start zu stellen (Blick wie beim Start), dann `fackeln zuhause` und
  `fackeln`.

## Bericht

Steht nach jedem Auftrag in `/var/fackeln/bericht.txt`, zum Beispiel:

```
fackeln Bericht
Modus: flaeche 12x13, hoehe 3
Ziel: Blocklicht 1 (Standard)
Licht: fackel (14)
Erkundet: 361 Luftzellen, 0 Scans, 706 Blicke, 186 Schritte
Spawnstellen: 156
Dunkel vorher: 156
Plan: 1 (Untergrenze 1, gierig 1, gitter 1)
Gesetzt: 1
Fehlgeschlagen: 0 (schutz 0, geht nicht 0, belegt 0, weg 0, sperrt 0, weit 0)
Noch dunkel: 0 (nicht abdeckbar 0)
Messung: 0 gleich, 0 heller, 0 dunkler
Messung danach: 0 gleich, 0 heller, 0 dunkler
Sprit: 1000 -> 814
Status: fertig
```

- **Plan:** Anzahl Lichter; dazu die untere Schranke (weniger geht nicht),
  das Ergebnis der einfachen gierigen Auswahl und das des Rautengitters.
- **Fehlgeschlagen:** `schutz` = Spawnschutz, `geht nicht` = Setzen
  verweigert (z. B. Claim), `belegt` = Platz nicht mehr frei, `weg` = nicht
  erreichbar, `sperrt` = das Licht hätte ihr den Weg versperrt, `weit` = zu
  weit für den Brennstoff.
- **Noch dunkel / nicht abdeckbar:** dunkle Stellen, für die es keinen
  erreichbaren Platz gibt (z. B. hinter einer Wand am Rand des Gebiets).
- **Messung:** nur mit Environment Detector – gemessenes gegen gerechnetes
  Licht vor dem Setzen, „danach“ auf dem Heimweg.

## Hintergrund (im Quellcode nachgeprüft)

Geprüft für Minecraft 1.21.1, CC: Tweaked 1.120.2 und Advanced
Peripherals 0.8.2a:

- **Spawnregel:** In Oberwelt und End spawnen Monster nur bei Blocklicht 0
  an ihrer Stelle – Ziel 1 reicht. Im Nether zählt das Blocklicht erst ab 8
  (Ziel 8); Ghasts, Piglins, Zombifizierte Piglins, Magmawürfel und Lohen
  achten dort gar nicht auf Licht. Dimensionen aus Mods sind unbekannt: Ziel
  1 und ein Hinweis, mit `ziel=N` anpassbar.
- **Lichtwerte:** Fackel 14, Seelenfackel 10, Laterne 15, Seelenlaterne 10,
  Glowstone, Seelaterne und Lava 15.
- **Spawnboden:** Glas, Eis, Laub, Grundgestein und Magmablöcke sind kein
  Spawnboden; Packeis und Blaueis schon. An Laub hält keine Fackel.
- **Environment Detector:** `getBlockLightLevel()` misst einen Block über der
  Turtle, nicht an ihrer eigenen Stelle.
- **Geo Scanner:** heißt `scanBlocks(radius)`, scannt einen Würfel, bis
  Radius 8 kostenlos, danach 2 s Abklingzeit.
- **Turtle setzen/fahren:** `place` setzt das Licht immer in das Feld direkt
  davor (bzw. darunter/darüber); Fackeln brauchen Boden oder eine Wand,
  Laternen Boden oder Decke. Beim Fahren zerstört eine Turtle ersetzbare
  Blöcke wie Gras – deshalb prüft `fackeln` jeden Schritt vorher.

## Grenzen

- Kein GPS: die Position kommt aus den eigenen Schritten. Ohne Scanner kann
  die Blickrichtung nach einem Neustart auf gleichförmigem Boden (freie
  Wiese ohne Merkmale, oder ganz am Anfang, wenn sie noch wenig kennt)
  unklar bleiben – dann `fackeln zuhause`. Es helfen Blöcke auf ihrer
  Fahrhöhe, die sie schon gesehen hat: die Truhe am Start, Wände, Bäume.
  Boden und Decke helfen nicht, die sehen überall gleich aus.
- Ohne Scanner kommt sie nur über Stufen von einem Block; höhere Absätze
  und Bereiche hinter Hindernissen bleiben unerkundet.
- Gemessenes Licht von Quellen, die später ausgehen (Redstone-Lampe, Kerze,
  Feuer), kann eine Stelle hell erscheinen lassen, die später wieder dunkel
  wird.
- Ertrunkene spawnen im Wasser – Wasser wird nicht ausgeleuchtet.
- Stufen, Treppen und ähnliche Teilblöcke werden vorsichtig wie volle Blöcke
  behandelt; im Zweifel wird eher ein Licht mehr gesetzt.
- Große Gebiete (64 × 64) brauchen einige Zeit zum Rechnen.
- Im Spiel nicht in jeder Situation getestet – zuerst in einer Testwelt
  ausprobieren.
