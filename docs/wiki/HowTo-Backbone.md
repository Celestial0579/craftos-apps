# HowTo: Backbone aufbauen

Das Backbone verbindet alle Standorte. Es besteht aus **Core-Routern**, die
sich an einem **Internet-Knoten** treffen. Die Wege lernen alle Router selbst
(`bgp.lua`) – niemand muss Routen von Hand pflegen.

```
               Internet-Knoten 100.100.0.0/24 (Ender)
        ┌───────────────────┬────────────────────┐
     Core 1 (AS 64513)   Core 2 (AS 64514)   Dienste-Core (AS 64522)
     100.100.0.1         100.100.0.2         100.100.0.10
        │ 100.64.1.1/30     │ 100.64.2.1/30       │ 100.64.0.1/30
        ▼                   ▼                     ▼
     Basis 1             Basis 2              Basis 0 (Root-DNS)
```

## Wie viele Cores?

- **Kleiner Server** (ein paar Spieler): ein Core reicht, oder ganz ohne –
  siehe [Einfache Variante](#einfache-variante-ohne-cores).
- Ein Core hat 6 Seiten: **1 Modem Internet-Knoten + bis zu 5 Standorte**.
  Mehr Standorte → weiteren Core aufstellen.
- Für Ausfallsicherheit: mindestens zwei Cores, wichtige Standorte an beide
  anbinden ([Zweitanbindung](HowTo-Standort-anbinden#zweitanbindung-multihoming)).

## Wichtig: Ender-Modems

Ender-Modems haben unbegrenzte Reichweite und **hören sich alle
gegenseitig** – egal ob Internet-Knoten oder Transfernetz. Getrennt werden
die Netze nur durch die Adressen. Deshalb:

- Jedes Netz bekommt seinen **eigenen Adressbereich** (siehe [Netzplan](Netzplan)).
- Jede Verbindung ein **eigenes Modem** (ein Modem = eine Adresse).
- Ender-Modems gehen auch über Dimensionen hinweg – praktisch für Nether-
  oder End-Standorte.

## 1. Core-Router bauen

1. Computer aufstellen, **Ender-Modems** anbringen: eins für den Internet-
   Knoten, eins je angeschlossenem Standort.
2. Software:

   ```
   wget https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua /Apps/update.lua
   /Apps/update
   update installiere router
   ```

3. `netzassistent` → **Router**:

   | Modem | IP | Maske |
   |---|---|---|
   | Ender 1 (Internet-Knoten) | `100.100.0.K` | `255.255.255.0` |
   | Ender 2 (Transfer zu Basis N) | `100.64.N.1` | `255.255.255.252` |
   | weitere Ender | `100.64.M.1` … | `255.255.255.252` |

   K = Nummer des Cores (1, 2, 3 …).

4. **Automatisches Routing** → *Ja*, AS **`64512 + K`** (Core 1 = `64513`).
5. Gateway **leer**, DNS `10.0.0.53`.
6. **Firewall**: Für Cores *Nein* wählen (ein Core leitet nur durch) –
   oder von Hand eine kleine Regel anlegen, siehe unten.
7. Neu starten.

### Firewall für einen Core (optional)

`/etc/firewall.cfg`:

```
# Verwaltung nur vom Router selbst, Routing und Ping erlauben, alles durchleiten
standard ein sperren
standard weiter erlauben
erlauben ein icmp
erlauben ein udp port 179
erlauben ein tcp port 179
```

## 2. Kontrolle

Am Core-Bildschirm zeigt `router` die Nachbarn und gelernten Wege:

```
BGP AS 64513 - Nachbarn:
  100.100.0.2  AS 64514  aktiv  3 Wege
  100.64.1.2   AS 65001  aktiv  1 Wege
Wege:
  10.1.0.0/255.255.255.0 ueber 100.64.1.2 [65001]
  10.2.0.0/255.255.255.0 ueber 100.100.0.2 [64514 65002]
```

- **aktiv** = Sitzung steht. Hello kommt alle 10 s, die Sitzung steht
  meist nach 10–20 s.
- Fällt ein Nachbar aus, werden seine Wege nach **35 s** zurückgezogen.

## Einfache Variante ohne Cores

Für wenige Standorte: alle **Basis-Router** hängen direkt am Internet-Knoten
(`100.100.0.0/24`) – jeder bekommt dort eine Adresse (z. B. Basis 3 →
`100.100.0.103`). Das Routing funktioniert genauso, nur ohne Trennung
zwischen „Provider“ und „Kunde“. Später lässt sich problemlos auf Cores
umbauen.

## Weiter

→ [HowTo: Standort anbinden](HowTo-Standort-anbinden) ·
[HowTo: Dienste](HowTo-Dienste) (Root-DNS gehört in Basis 0)
