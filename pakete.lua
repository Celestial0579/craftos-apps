-- pakete.lua - Paketliste fuer den Updater (update.lua)
--
-- Jede neue .lua-Datei im Repo muss hier in einem Paket stehen, sonst
-- liefert der Updater sie nicht aus.
--
--   dateien  = Dateien des Pakets (landen in /Apps)
--   braucht  = Pakete, die automatisch mitkommen
--   intern   = true: Bibliothek, wird nicht in der Auswahl angezeigt
--   geraet   = "turtle" / "computer" / "erweitert" / "pocket": Vorschlag beim ersten Start

return {
  basis = {
    text = "Updater", intern = true,
    dateien = { "update.lua", "install.lua" },
  },

  -- Turtles
  holz = {
    text = "Holzfaeller (Felling Turtle: Farm und Wildmodus)", geraet = "turtle",
    dateien = { "holzfaeller.lua" },
  },
  bergbau = {
    text = "Bergbau (Mining Turtle: Erze orten, Streifenabbau)", geraet = "turtle",
    dateien = { "bergbau.lua" },
  },
  feld = {
    text = "Feld (Farming Turtle: ernten, pflanzen, duengen)", geraet = "turtle",
    dateien = { "feld.lua" },
  },
  ["kampf-basis"] = {
    text = "Bibliothek der Melee-Programme", intern = true,
    dateien = { "kampf.lua" },
  },
  tierfarm = {
    text = "Tierfarm (Melee Turtle)", geraet = "turtle",
    dateien = { "tierfarm.lua" }, braucht = { "kampf-basis" },
  },
  monsterabwehr = {
    text = "Monsterabwehr (Melee Turtle)", geraet = "turtle",
    dateien = { "monsterabwehr.lua" }, braucht = { "kampf-basis" },
  },
  spielerabwehr = {
    text = "Spielerabwehr (Melee Turtle)", geraet = "turtle",
    dateien = { "spielerabwehr.lua" }, braucht = { "kampf-basis" },
  },
  bodyguard = {
    text = "Bodyguard (Melee Turtle)", geraet = "turtle",
    dateien = { "bodyguard.lua" }, braucht = { "kampf-basis" },
  },
  fackeln = {
    text = "Fackeln (Turtle: dunkle Stellen nach Lichtlevel ausleuchten)", geraet = "turtle",
    dateien = { "fackeln.lua", "fackeln_kern.lua" },
  },

  -- Computer
  office = {
    text = "Office (Text, Tabelle, Drucken)", geraet = "computer",
    dateien = { "office.lua" },
  },
  desktop = {
    text = "Desktop (Fenster, Maus - erweiterter Computer)", geraet = "erweitert",
    dateien = { "desktop.lua" },
  },

  -- Modpack-Peripherie (siehe Wiki: Modpack-Peripherie)
  energie = {
    text = "Energie-Monitor (Speicher, Energy Detector, Energy Meter)", geraet = "computer",
    dateien = { "energie.lua" }, braucht = { "netz-basis" },
  },
  lager = {
    text = "Lager-Terminal (ME/RS Bridge: suchen, auslagern, herstellen)", geraet = "computer",
    dateien = { "lager.lua" }, braucht = { "netz-basis" },
  },

  -- Pocket-Computer
  mobil = {
    text = "Mobil (Funknetz, Anmeldung, Dateien, KI)", geraet = "pocket",
    dateien = { "mobil.lua", "mobilnetz.lua" },
    braucht = { "netz-basis", "ad-basis", "smb-client", "ai-client", "funk-tls" },
  },
  zugangspunkt = {
    text = "Funk-Zugangspunkt fuer Pocket-Computer",
    dateien = { "zugangspunkt.lua" },
    braucht = { "ent-krypto", "funk-tls" },   -- ent-krypto fuer den optionalen Schluessel
  },
  ["funk-tls"] = {
    text = "Ueber Funk nur TLS (Filter fuer Pocket und Zugangspunkt)", intern = true,
    dateien = { "tlsfilter.lua" },
  },

  -- Internet
  ["netz-basis"] = {
    text = "Netzwerk-Grundlage (IP-Stack, Assistent, Werkzeug)", intern = true,
    dateien = { "ipstack.lua", "ui.lua", "netzwerk.lua", "netzassistent.lua", "cttp.lua" },
  },
  browser = {
    text = "Webbrowser", geraet = "computer",
    dateien = { "browser.lua" }, braucht = { "netz-basis", "tls" },
  },
  mail = {
    text = "Mailprogramm", geraet = "computer",
    dateien = { "mail.lua" }, braucht = { "netz-basis", "tls" },
  },
  router = {
    text = "Router mit automatischem Routing, Firewall und NAT",
    dateien = { "router.lua", "bgp.lua", "nat.lua" }, braucht = { "netz-basis" },
  },
  dnsserver = {
    text = "DNS-Server",
    dateien = { "dnsserver.lua" }, braucht = { "netz-basis" },
  },
  dhcpserver = {
    text = "DHCP-Server",
    dateien = { "dhcpserver.lua" }, braucht = { "netz-basis" },
  },
  webserver = {
    text = "Webserver",
    dateien = { "webserver.lua" }, braucht = { "netz-basis", "tls" },
  },
  mailserver = {
    text = "Mailserver",
    dateien = { "mailserver.lua" }, braucht = { "netz-basis", "tls" },
  },
  gitspiegel = {
    text = "Git-Spiegel (Repo-Stand fuer Computer ohne HTTP)",
    dateien = { "gitspiegel.lua" }, braucht = { "netz-basis", "tls" },
  },
  radio = {
    text = "Radio (Sender, Empfaenger, Durchsagen)", geraet = "computer",
    dateien = { "radio.lua", "radio_kern.lua" }, braucht = { "netz-basis" },
  },

  -- Enterprise-Infrastruktur (Bibliotheken, Clients, Server)
  ["ent-krypto"] = {
    text = "Enterprise Krypto- und Protokoll-Basis", intern = true,
    dateien = { "ent_krypto.lua", "ent_proto.lua" }, braucht = { "tls" },
  },
  tls = {
    text = "TLS-Verschluesselung (ccryptolib)", intern = true,
    dateien = {
      "tls.lua",
      "ccryptolib/LICENSE", "ccryptolib/HERKUNFT.md",
      "ccryptolib/aead.lua", "ccryptolib/blake3.lua", "ccryptolib/chacha20.lua",
      "ccryptolib/config.lua", "ccryptolib/ed25519.lua", "ccryptolib/poly1305.lua",
      "ccryptolib/random.lua", "ccryptolib/sha256.lua", "ccryptolib/util.lua",
      "ccryptolib/x25519.lua", "ccryptolib/x25519c.lua",
      "ccryptolib/internal/curve25519.lua", "ccryptolib/internal/edwards25519.lua",
      "ccryptolib/internal/fp.lua", "ccryptolib/internal/fq.lua",
      "ccryptolib/internal/hw.lua", "ccryptolib/internal/mp.lua",
      "ccryptolib/internal/packing.lua", "ccryptolib/internal/sha512.lua",
      "ccryptolib/internal/util.lua",
    },
  },
  ["tls-ca"] = {
    text = "TLS-Zertifizierungsstelle (CA-Computer)", geraet = "computer",
    dateien = { "tls_ca.lua" }, braucht = { "tls" },
  },
  ["ad-basis"] = {
    text = "AD-Client-Bibliothek (SSO, GPOs)", intern = true,
    dateien = { "ad_client.lua" }, braucht = { "netz-basis", "ent-krypto" },
  },
  ["ad-dc"] = {
    text = "AD Domain Controller (LDAP, SSO, GPOs)",
    dateien = { "ad_dc.lua", "ad_admin.lua" }, braucht = { "netz-basis", "ent-krypto", "ad-basis" },
  },
  ["ad-admin"] = {
    text = "AD-Verwaltungswerkzeug (Client)", geraet = "computer",
    dateien = { "ad_admin.lua" }, braucht = { "ad-basis" },
  },
  ["smb-client"] = {
    text = "SMB-Client & /net-VFS-Overlay", geraet = "computer",
    dateien = { "smb_client.lua" }, braucht = { "netz-basis", "ent-krypto", "ad-basis" },
  },
  ["smb-server"] = {
    text = "Zentraler SMB-Fileserver",
    dateien = { "smb_server.lua" }, braucht = { "netz-basis", "ent-krypto" },
  },
  smartcard = {
    text = "Smartcard-Login mit NFC-Karten (Client)", geraet = "computer",
    dateien = { "smartcard.lua" }, braucht = { "ent-krypto", "ad-basis" },
  },
  ["smartcard-admin"] = {
    text = "Smartcard-Ausstellung (Admin, NFC Reader)", geraet = "computer",
    dateien = { "smartcard_admin.lua" }, braucht = { "smartcard", "ad-basis" },
  },
  ["ai-client"] = {
    text = "AI-Gateway-Client & Chat-App", geraet = "computer",
    dateien = { "ai_client.lua", "ai_chat.lua" }, braucht = { "netz-basis", "ent-krypto", "ad-basis" },
  },
  ["ai-gateway"] = {
    text = "Zentrales AI-Gateway (Responses API)",
    dateien = { "ai_gateway.lua" }, braucht = { "netz-basis", "ent-krypto" },
  },
}
