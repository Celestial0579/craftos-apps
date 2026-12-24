#!/usr/bin/env python3
"""Integrationstests in CraftOS-PC (mehrere Computer, ein Netzwerk).

Aufruf:
    python tests/run.py [szenario ...] [--craftos PFAD] [--timeout SEK] [--keep]

Jedes Szenario startet mehrere CraftOS-PC-Computer in einem frischen
Datenordner. Computer 0 startet die anderen per periphemu. Der Test-Client
schreibt /result.txt (Zeilen "OK"/"FAIL", am Ende "DONE").

Ohne --craftos wird $CRAFTOS_PC oder "craftos" im PATH benutzt.
Es werden nur Testpasswoerter verwendet, keine echten Schluessel.
"""
import argparse
import os
import shutil
import subprocess
import sys
import tempfile
import time
from pathlib import Path

REPO = Path(__file__).resolve().parent.parent
TESTS = REPO / "tests"
# Frist ohne Abgeben, bevor CraftOS-PC einen Computer abbricht (ms)
ABBRUCH_MS = 60000

# Szenario -> Liste von (Computer-ID, Rollen-Skript). Der letzte ist der Test-Client.
SZENARIEN = {
    "syntax": [
        (0, "szenarien/syntax.lua"),
    ],
    # Modpack-Apps (energie, lager) gegen nachgebildete Peripherie
    "module": [
        (0, "szenarien/module.lua"),
    ],
    "backbone": [
        (0, "szenarien/backbone/dienste.lua"),
        (1, "szenarien/backbone/web.lua"),
        (2, "szenarien/backbone/basis0.lua"),
        (3, "szenarien/backbone/core1.lua"),
        (4, "szenarien/backbone/core2.lua"),
        (5, "szenarien/backbone/basis1.lua"),
        (6, "szenarien/backbone/client.lua"),
    ],
    # Auswahlliste von install/update (GitHub nachgebildet, ohne Netz)
    "installer": [
        (0, "szenarien/installer.lua"),
    ],
    "tls": [
        (0, "szenarien/tls/server.lua"),
        (1, "szenarien/tls/client.lua"),
    ],
    "dienste": [
        (0, "szenarien/dienste/dns.lua"),
        (1, "szenarien/dienste/dhcp.lua"),
        (2, "szenarien/dienste/mail_alpha.lua"),
        (3, "szenarien/dienste/mail_beta.lua"),
        (4, "szenarien/dienste/client.lua"),
    ],
    "fackeln": [
        (0, "szenarien/fackeln.lua"),
    ],
    "enterprise": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/server/dc.lua"),
        (2, "szenarien/server/smb.lua"),
        (3, "szenarien/server/ai.lua"),
        (4, "szenarien/enterprise_client.lua"),
    ],
    "desktop": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/server/dc_kurz.lua"),
        (2, "szenarien/server/smb.lua"),
        (3, "szenarien/desktop_client.lua"),
    ],
    "sitzung": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/sitzung/dc_tls.lua"),
        (2, "szenarien/sitzung/dc_klar.lua"),
        (3, "szenarien/sitzung/client.lua"),
    ],
    "smb": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/server/dc.lua"),
        (2, "szenarien/smb/server.lua"),
        (3, "szenarien/smb/client.lua"),
    ],
    "tlsdienste": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/tlsdienste/ca_web.lua"),
        (2, "szenarien/tlsdienste/mail_post.lua"),
        (3, "szenarien/tlsdienste/mail_bahn.lua"),
        (4, "szenarien/tlsdienste/client.lua"),
    ],
    "gitspiegel": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/gitspiegel/spiegel.lua"),
        (2, "szenarien/gitspiegel/client.lua"),
    ],
    # Pocket-Computer mit Funkmodem: Zentrale (Server, Netz 0) und Aussenposten
    # (Netz 2) hinter einem Router, je ein Funk-Zugangspunkt, dazu "Halle" mit
    # Schluessel am Kabel der Zentrale; DC, SMB und AI nur mit TLS (Test-CA,
    # tests/lib/testca.lua). Computer 0 bildet die Funkreichweite
    # nach (Netze 31-34) und hoert am Kabel der Zentrale mit. Computer 0
    # startet erst nach allen anderen - der DNS-Server muss frueher laufen,
    # sonst fehlen die A-Records von DC und SMB (sie tragen sich nur beim
    # Start ein).
    "mobile": [
        (0, "szenarien/mobile/luft.lua"),
        (1, "szenarien/server/dns.lua"),
        (2, "szenarien/mobile/tls_dc.lua"),
        (3, "szenarien/mobile/tls_smb.lua"),
        (4, "szenarien/mobile/tls_ai.lua"),
        (5, "szenarien/mobile/router.lua"),
        (6, "szenarien/mobile/dhcp_a.lua"),
        (7, "szenarien/mobile/dhcp_b.lua"),
        (8, "szenarien/mobile/ap_a.lua"),
        (9, "szenarien/mobile/ap_b.lua"),
        (10, "szenarien/mobile/ap_c.lua"),
        (11, "szenarien/mobile/pocket.lua"),
    ],
    # NAT: Einheitstest von nat.lua (ohne Netz)
    "nateinheit": [
        (0, "szenarien/nat/einheit.lua"),
    ],
    # NAT: zwei Basen mit gleichem Adressbereich hinter NAT-Routern, Kern mit
    # BGP und DNS draussen (Masquerading, Portweiterleitung, Hairpin,
    # Traceroute, Firewall, BGP-Meldungen)
    "nat": [
        (0, "szenarien/nat/dns.lua"),
        (1, "szenarien/nat/kern.lua"),
        (2, "szenarien/nat/router_a.lua"),
        (3, "szenarien/nat/router_b.lua"),
        (4, "szenarien/nat/web_a.lua"),
        (5, "szenarien/nat/web_b.lua"),
        (6, "szenarien/nat/innen_router.lua"),
        (7, "szenarien/nat/client.lua"),
    ],
    # TLS ohne CA: Vertrauen beim ersten Kontakt (TOFU), Faelscher im Netz
    "tofu": [
        (0, "szenarien/server/dns.lua"),
        (1, "szenarien/tofu/server.lua"),
        (2, "szenarien/tofu/falsch.lua"),
        (3, "szenarien/tofu/client.lua"),
    ],
    "radio": [
        (0, "szenarien/radio/sender.lua"),
        (1, "szenarien/radio/empfaenger.lua"),
        (2, "szenarien/radio/empfaenger.lua"),
        (3, "szenarien/radio/client.lua"),
    ],
}

PACKAGE_PATH = ("?;?.lua;?/init.lua;/rom/modules/main/?;/rom/modules/main/?.lua;"
                "/rom/modules/main/?/init.lua;/Apps/?.lua;/test/?.lua")


def startup_lua(eigene_id, andere):
    zeilen = [
        'settings.set("shell.package_path", "%s")' % PACKAGE_PATH,
        'settings.set("motd.enable", false)',
    ]
    # gestaffelt starten: CraftOS-PC liest bios.lua sonst gelegentlich
    # unvollstaendig, wenn viele Computer gleichzeitig hochfahren
    for cid in andere:
        zeilen.append('periphemu.create(%d, "computer") sleep(0.5)' % cid)
    zeilen.append('shell.run("/test/rolle.lua")')
    return "\n".join(zeilen) + "\n"


def bereite_vor(daten, rechner):
    ids = [cid for cid, _ in rechner]
    for cid, rolle in rechner:
        ziel = daten / "computer" / str(cid)
        (ziel / "Apps").mkdir(parents=True)
        (ziel / "test").mkdir()
        for lua in REPO.glob("*.lua"):
            shutil.copy(lua, ziel / "Apps" / lua.name)
        shutil.copytree(REPO / "ccryptolib", ziel / "Apps" / "ccryptolib")
        if (TESTS / "fixtures" / "tls").exists():
            (ziel / "test" / "tls").mkdir()
            for f in (TESTS / "fixtures" / "tls").iterdir():
                shutil.copy(f, ziel / "test" / "tls" / f.name)
        for lua in (TESTS / "lib").glob("*.lua"):
            shutil.copy(lua, ziel / "test" / lua.name)
        # gemeinsame Server-Rollen, damit Szenarien sie umhuellen koennen
        # (z. B. mobile: erst TLS einrichten, dann /test/server/dc.lua)
        (ziel / "test" / "server").mkdir()
        for lua in (TESTS / "szenarien" / "server").glob("*.lua"):
            shutil.copy(lua, ziel / "test" / "server" / lua.name)
        shutil.copy(TESTS / rolle, ziel / "test" / "rolle.lua")
        andere = [i for i in ids if i != cid] if cid == 0 else []
        (ziel / "startup.lua").write_text(startup_lua(cid, andere), encoding="utf-8")


def finde_craftos(wunsch):
    for kandidat in (wunsch, os.environ.get("CRAFTOS_PC"), shutil.which("craftos")):
        if kandidat and Path(kandidat).exists():
            return nur_konsole(kandidat)
    sys.exit("CraftOS-PC nicht gefunden (--craftos oder CRAFTOS_PC setzen)")


def nur_konsole(pfad):
    # Unter Windows oeffnet CraftOS-PC.exe (die Fenster-Version) bei
    # --headless ein Fehlerfenster auf dem Desktop. Nur die Konsolen-Version
    # benutzen; liegt sie daneben, sie nehmen, sonst abbrechen.
    p = Path(pfad)
    if p.name.lower() == "craftos-pc.exe":
        konsole = p.with_name("CraftOS-PC_console.exe")
        if konsole.exists():
            return str(konsole)
        sys.exit("%s ist die Fenster-Version; bitte CraftOS-PC_console.exe angeben" % pfad)
    return pfad


def lauf(name, craftos, timeout, behalten):
    rechner = SZENARIEN[name]
    client_id = rechner[-1][0]
    daten = Path(tempfile.mkdtemp(prefix="cc-test-%s-" % name))
    bereite_vor(daten, rechner)
    # CraftOS-PC bricht einen Computer ab, der zu lange nicht abgibt ("Too
    # long without yielding", Standard 17 s). Auf einem ausgelasteten Rechner
    # (CI) haengt schon ein einzelnes fs.open beim Start so lange; dann laeuft
    # die Rolle nie an. Fuer die Tests die Frist hochsetzen.
    (daten / "config").mkdir()
    (daten / "config" / "global.json").write_text('{"abortTimeout": %d}\n' % ABBRUCH_MS,
                                                   encoding="utf-8")
    ergebnis = daten / "computer" / str(client_id) / "result.txt"
    log = open(daten / "craftos.log", "wb")
    proc = subprocess.Popen([craftos, "--headless", "-d", str(daten), "-i", "0"],
                            stdout=log, stderr=subprocess.STDOUT, stdin=subprocess.DEVNULL)
    ende = time.time() + timeout
    text = ""
    try:
        while time.time() < ende:
            if ergebnis.exists():
                text = ergebnis.read_text(encoding="utf-8", errors="replace")
                if any(z.startswith("DONE") for z in text.splitlines()):
                    break
            if proc.poll() is not None:
                break
            time.sleep(1)
    finally:
        proc.kill()
        proc.wait()
        log.close()

    zeilen = text.splitlines()
    fehler = [z for z in zeilen if z.startswith("FAIL")]
    fertig = any(z.startswith("DONE") for z in zeilen)
    print("=== %s ===" % name)
    for z in zeilen:
        print("  " + z)
    if not fertig:
        print("  FAIL Zeitueberschreitung oder Absturz (kein DONE nach %ds)" % timeout)
        print("  Daten: %s" % daten)
    ok = fertig and not fehler and any(z.startswith("OK") for z in zeilen)
    if ok and not behalten:
        shutil.rmtree(daten, ignore_errors=True)
    elif behalten or not ok:
        print("  Daten behalten: %s" % daten)
    return ok


def main():
    ap = argparse.ArgumentParser()
    ap.add_argument("szenarien", nargs="*", default=list(SZENARIEN))
    ap.add_argument("--craftos")
    ap.add_argument("--timeout", type=int, default=300)
    ap.add_argument("--keep", action="store_true")
    a = ap.parse_args()
    craftos = finde_craftos(a.craftos)
    unbekannt = [s for s in a.szenarien if s not in SZENARIEN]
    if unbekannt:
        sys.exit("Unbekannte Szenarien: %s" % ", ".join(unbekannt))
    alle_ok = True
    for s in a.szenarien:
        alle_ok = lauf(s, craftos, a.timeout, a.keep) and alle_ok
    print("ALLE TESTS OK" if alle_ok else "TESTS FEHLGESCHLAGEN")
    sys.exit(0 if alle_ok else 1)


if __name__ == "__main__":
    main()
