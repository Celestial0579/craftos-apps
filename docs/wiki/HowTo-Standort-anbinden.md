# HowTo: Standort ans Backbone anbinden

Voraussetzung: der Standort läuft schon ([HowTo: Erster Standort](HowTo-Erster-Standort))
und es gibt einen Core ([HowTo: Backbone](HowTo-Backbone)).

Beispiel: **Basis 3** an **Core 2**.

## 1. Nummer holen

In der [Vergabeliste](Netzplan#vergabeliste) eintragen:

| N | Präfix | AS | Core | Transfernetz |
|---|---|---|---|---|
| 3 | `10.3.0.0/16` | 65003 | Core 2 | `100.64.3.0/30` |

## 2. Am Core: Modem dazu

1. Neues **Ender-Modem** an den Core-Computer.
2. `netzassistent` → **Router** erneut durchlaufen und das neue Modem mit
   `100.64.3.1` / `255.255.255.252` eintragen (die anderen Modems wie bisher).
3. Neu starten.

## 3. Am Basis-Router: Ender-Modem dazu

1. **Ender-Modem** an den Basis-Router (zusätzlich zum Kabel-Modem).
2. `netzassistent` → **Router**:

   | Modem | IP | Maske |
   |---|---|---|
   | Ender | `100.64.3.2` | `255.255.255.252` |
   | Kabel | `10.3.0.1` | `255.255.255.0` |

3. Automatisches Routing → *Ja*, AS **`65003`**.
4. Gateway **leer** (die Wege kommen per BGP), DNS **`10.0.0.53`**.
5. Firewall mit Grundschutz → *Ja*, innen = Kabel-Modem.
6. NAT einschalten? → meist *Nein*. *Ja* nur, wenn die Basis einen
   Adressbereich nutzt, den es schon gibt, oder verborgen bleiben soll.
   Dann: außen = Ender-Modem, Server per Portweiterleitung freigeben
   ([HowTo: Dienste](HowTo-Dienste#nat-und-portweiterleitung)).
7. Neu starten.

## 4. Prüfen

Am Basis-Router zeigt `router`:

```
BGP AS 65003 - Nachbarn:
  100.64.3.1  AS 64514  aktiv  5 Wege
```

Von einem Client im Standort:

```
netzwerk ping 10.0.0.53        # Root-DNS
netzwerk trace 10.1.0.1        # Weg zu Basis 1 ansehen
netzwerk dns web.mc
```

Wenn dein Standort einen eigenen DNS hat: dort **Weiter-DNS** `10.0.0.53`
eintragen (`netzassistent` → DNS-Server), damit Namen anderer Standorte
aufgelöst werden.

## Zweitanbindung (Multihoming)

Fällt Core 2 aus, ist Basis 3 sonst offline. Mit einer zweiten Leitung an
einen anderen Core geht der Verkehr automatisch über diese.

1. Am Basis-Router ein **weiteres Ender-Modem**: `100.65.3.2/30`.
2. An Core 1 ein Ender-Modem: `100.65.3.1/30`.
3. Bei beiden `netzassistent` → Router erneut durchlaufen, neu starten.

Normalerweise gewinnt der kürzere AS-Pfad, bei Gleichstand der Nachbar mit
der kleineren IP. Fällt ein Core aus, sind seine Wege nach spätestens
**35 s** weg und die Zweitanbindung übernimmt (getestet in
`tests/szenarien/backbone`).

## Checkliste

- [ ] Nummer N in der Vergabeliste eingetragen
- [ ] Transfernetz `100.64.N.0/30`: Core `.1`, Basis `.2`
- [ ] Eigene AS-Nummer `65000 + N`, nirgends doppelt
- [ ] Basis-Router: Gateway leer, DNS `10.0.0.53`
- [ ] Firewall-Grundschutz an, Server-Freigaben eingetragen
- [ ] `netzwerk ping 10.0.0.53` klappt vom Client
