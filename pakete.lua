-- pakete.lua - Paketliste fuer den Updater (update.lua)
--
-- Jede neue .lua-Datei im Repo muss hier in einem Paket stehen, sonst
-- liefert der Updater sie nicht aus.
--
--   dateien  = Dateien des Pakets (landen in /Apps)
--   braucht  = Pakete, die automatisch mitkommen
--   intern   = true: Bibliothek, wird nicht in der Auswahl angezeigt
--   geraet   = "turtle" / "computer" / "erweitert": Vorschlag beim ersten Start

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

  -- Computer
  office = {
    text = "Office (Text, Tabelle, Drucken)", geraet = "computer",
    dateien = { "office.lua" },
  },
  desktop = {
    text = "Desktop (Fenster, Maus - erweiterter Computer)", geraet = "erweitert",
    dateien = { "desktop.lua" },
  },

  -- Internet
  ["netz-basis"] = {
    text = "Netzwerk-Grundlage (IP-Stack, Assistent, Werkzeug)", intern = true,
    dateien = { "ipstack.lua", "ui.lua", "netzwerk.lua", "netzassistent.lua" },
  },
  browser = {
    text = "Webbrowser", geraet = "computer",
    dateien = { "browser.lua" }, braucht = { "netz-basis" },
  },
  mail = {
    text = "Mailprogramm", geraet = "computer",
    dateien = { "mail.lua" }, braucht = { "netz-basis" },
  },
  router = {
    text = "Router mit automatischem Routing und Firewall",
    dateien = { "router.lua", "bgp.lua" }, braucht = { "netz-basis" },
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
    dateien = { "webserver.lua" }, braucht = { "netz-basis" },
  },
  mailserver = {
    text = "Mailserver",
    dateien = { "mailserver.lua" }, braucht = { "netz-basis" },
  },
}
