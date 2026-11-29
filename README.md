# cc-turtles

Programme für CC: Tweaked (CraftOS 1.9) und Advanced Peripherals, geschrieben
für das Modpack FTB Evolution (Minecraft 1.21.1, NeoForge).

## Installieren im Spiel

```
wget https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/install.lua install
install alles
```

Oder nur ein Paket: `install holz`, `install bergbau`, `install feld`,
`install kampf`, `install office`. Erneutes `install` holt Updates.

Ohne HTTP (manche Server schalten es ab): die `.lua`-Dateien einfach ins
Fenster der Turtle bzw. des Computers ziehen.

## Programme

| Programm | Turtle | Aufruf |
|---|---|---|
| `holzfaeller.lua` | Felling Turtle (Axt) | `holzfaeller farm`, `holzfaeller wild [radius]` |
| `bergbau.lua` | Mining Turtle (Spitzhacke) | `bergbau erz <radius> [tiefe]`, `bergbau streifen <laenge> [tiefe]` |
| `feld.lua` | Farming Turtle (Hacke) | `feld <laenge> <breite> [minuten]` |
| `tierfarm.lua` | Melee Turtle (Schwert) | `tierfarm <tier> [bestand] [radius]` |
| `monsterabwehr.lua` | Melee Turtle | `monsterabwehr [radius]` |
| `spielerabwehr.lua` | Melee Turtle | `spielerabwehr <radius> <erlaubt1> [...]` |
| `bodyguard.lua` | Melee Turtle | `bodyguard <besitzer> [abstand] [schutzradius]` |
| `office.lua` | Computer | `office` |

`kampf.lua` ist die gemeinsame Bibliothek der Melee-Programme und muss
im selben Ordner liegen.

Gemeinsam haben die Turtle-Programme:

- GPS (Ender-Modem) für Position und Blickrichtung, optional
- Geräte aus Advanced Peripherals (Geo Scanner, Environment Detector,
  Player Detector, Chat Box): was nicht angelegt ist, liegt im Inventar,
  die Turtle tauscht selbst
- Brennstoff aus allen Truhen ringsum, Kohle zuerst
- Fortschritt wird gespeichert, nach Neustart geht es weiter
  (für Autostart: `edit startup.lua` → `shell.run("programm")`)

Die Details stehen jeweils oben in der Datei.

## Hinweis

Nicht in jeder Situation im Spiel getestet - zuerst in einer Testwelt ausprobieren.
