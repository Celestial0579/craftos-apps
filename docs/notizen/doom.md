# Notizen: DOOM für CraftOS (zurückgestellt)

Stand 30.11.2026 – auf Wunsch zurückgestellt, hier zum späteren Weitermachen.

## Optionen

| Variante | Lizenz | Läuft in Minecraft? | Aufwand |
|---|---|---|---|
| **MCJack123/DOOM-CC** – echter DOOM-C-Code in einem RISC-V-Emulator (`riscvcc.lua`) | DOOM Source License + GPLv2 (Emulator); Repo ohne SPDX-Lizenz | **Nein, praktisch nicht**: braucht laut README *CraftOS-PC Accelerated mit FFI*, im Spiel (Cobalt-VM) viel zu langsam | gering, aber nur für CraftOS-PC |
| **Eigener Raycaster in Lua** (Wolfenstein-/DOOM-artig) mit Freedoom-Grafiken | eigener Code MIT, Freedoom BSD-3 | ja, Ziel 10–20 FPS auf erweitertem Computer/Monitor mit Teletext-Pixeln (2×3 je Zeichen) | mittel–hoch |
| Echter Port von Quellcode nach Lua | GPL (linuxdoom) | zu langsam | sehr hoch |

## Empfehlung

Eigener Raycaster als eigenes Paket `doom` (geraet = erweitert):
- Rendering mit `term.blit` und Teletext-Zeichen (0x80–0x9F), Palette per `term.setPaletteColour` an Freedoom angepasst
- Levels als einfache Raster (später WAD-Leser für Freedoom-E1M1 nur Geometrie)
- Steuerung Tastatur (W/A/S/D, Pfeile, Leertaste), Sound über `speaker.playNote`
- Kein WAD/Asset von id Software ins Repo (Lizenz). Freedoom-Assets nur mit BSD-Hinweis.
- GPL-Code (DOOM-CC) **nicht** ins MIT-Repo mischen – falls gewünscht, separates Repo.

## Offene Fragen an den Nutzer

- Raycaster eigener Bauart ok, oder unbedingt echter DOOM-Code (dann nur CraftOS-PC)?
- Monitor-Betrieb (größere Auflösung) gewünscht?
