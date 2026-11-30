# Netzplan

Der Stack funktioniert mit jedem Adressplan. Wer sich an diesen hält, kann
sein Netz **ohne Absprache** an andere anschließen. Die ausführliche
Begründung steht in [NETZPLAN.md](https://github.com/Celestial0579/craftos-apps/blob/main/NETZPLAN.md).

```
                Internet-Knoten (Peering-LAN, Ender-Modems)
                100.100.0.0/24
        ┌──────────────┬──────────────┬──────────────┐
     Core 1         Core 2         Core 3         Dienste-Core
  100.100.0.1    100.100.0.2    100.100.0.3     100.100.0.10
     │                 │                              │
 100.64.1.0/30    100.64.2.0/30                  100.64.0.0/30
     │                 │                              │
  Basis 1           Basis 2                       Basis 0: Dienste
 10.1.0.0/16       10.2.0.0/16                    10.0.0.0/16 (Root-DNS ...)
```

## Adressen

| Zweck | Bereich | Regel |
|---|---|---|
| Internet-Knoten | `100.100.0.0/24` | eine Adresse je Core-Router |
| Transfernetz Core ↔ Basis N | `100.64.N.0/30` | Core `.1`, Basis `.2`, Maske `255.255.255.252` |
| Zweitanbindung Basis N | `100.65.N.0/30` | wie oben, an einen anderen Core |
| Standort N | `10.N.0.0/16` | N = 1 … 254 |
| Dienste (Basis 0) | `10.0.0.0/16` | Root-DNS, zentrale Server |
| Labor | `10.255.0.0/16` | nie ans Backbone |

`/31` geht nicht – Transfernetze immer `/30`.

### Innerhalb eines Standorts

| Netz | Zweck | Adressen |
|---|---|---|
| `10.N.0.0/24` | Haus-Netz | Router `.1`, DHCP `.3`, eigener DNS `.53`, feste Geräte `.10`–`.99`, DHCP `.100`–`.199` |
| `10.N.1.0/24` | Server (von außen erreichbar) | ab `.10` |
| `10.N.2.0/24` | Turtles | |

## AS-Nummern

| Wer | AS |
|---|---|
| Core-Router K | `64512 + K` (Core 1 = `64513`) |
| Dienste (Basis 0) | `65000` |
| Standort N | `65000 + N` (Basis 1 = `65001`) |

**Jeder Router braucht eine eigene AS-Nummer.** Zwei Router mit derselben
Nummer verwerfen gegenseitig ihre Wege (Schleifenschutz).

## Namen

- Alles endet auf **`.mc`** (`shop.mc`, `post.mc`).
- Root-DNS: **`10.0.0.53`** – bei allen Computern als DNS eintragen.
- Ein Name gehört dem, der ihn zuerst einträgt (nach IP).
- Enterprise-Domains (AD) z. B. `ad.local` oder `firma.mc`.

## Vergabeliste

Wie bei einer Registry: Bevor ein Standort ans Netz geht, trägt er sich hier
ein (Wiki bearbeiten oder Pull Request auf `NETZPLAN.md`).

| N | Standort / Besitzer | Präfix | AS | Core | Transfernetz |
|---|---|---|---|---|---|
| 0 | Dienste | `10.0.0.0/16` | 65000 | Dienste-Core | `100.64.0.0/30` |
| 1 | | `10.1.0.0/16` | 65001 | | `100.64.1.0/30` |
| 2 | | `10.2.0.0/16` | 65002 | | `100.64.2.0/30` |
