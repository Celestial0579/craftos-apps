-- install.lua - laedt die Programme aus dem GitHub-Repo cc-turtles
--
-- Holen (einmalig, im Spiel):
--   wget https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/install.lua install
-- Benutzen:
--   install            - zeigt die Pakete
--   install holz       - Holzfaeller (Felling Turtle)
--   install bergbau    - Bergbau (Mining Turtle)
--   install feld       - Feld (Farming Turtle)
--   install kampf      - Tierfarm, Monster-/Spielerabwehr, Bodyguard (Melee Turtle)
--   install office     - Office (Computer)
--   install netz       - Internet: IP-Stack, Router, DHCP, DNS, Web, Mail
--   install desktop    - Fensteroberflaeche mit Maus (erweiterter Computer)
--   install alles      - alles
-- Vorhandene Dateien werden ueberschrieben (Updates). Einstellungen und
-- Spielstaende (holz_home, berg_auftrag ...) bleiben erhalten.

local BASIS = "https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/"

local PAKETE = {
  holz    = { "holzfaeller.lua" },
  bergbau = { "bergbau.lua" },
  feld    = { "feld.lua" },
  kampf   = { "kampf.lua", "tierfarm.lua", "monsterabwehr.lua", "spielerabwehr.lua", "bodyguard.lua" },
  office  = { "office.lua" },
  netz    = { "ipstack.lua", "ui.lua", "netzwerk.lua", "router.lua", "dhcpserver.lua",
              "dnsserver.lua", "webserver.lua", "browser.lua", "mailserver.lua", "mail.lua",
              "netzassistent.lua" },
  desktop = { "desktop.lua" },
}
local REIHENFOLGE = { "holz", "bergbau", "feld", "kampf", "office", "netz", "desktop" }

local args = { ... }
local wahl = args[1] and args[1]:lower()

if not http then
  printError("HTTP ist in diesem Spiel/Server abgeschaltet - Installation nicht moeglich.")
  return
end

if not wahl or (wahl ~= "alles" and not PAKETE[wahl]) then
  print("Aufruf: install <paket>")
  for _, p in ipairs(REIHENFOLGE) do
    print("  " .. p .. ": " .. table.concat(PAKETE[p], ", "))
  end
  print("  alles")
  return
end

local liste = {}
if wahl == "alles" then
  for _, p in ipairs(REIHENFOLGE) do
    for _, d in ipairs(PAKETE[p]) do liste[#liste + 1] = d end
  end
else
  liste = PAKETE[wahl]
end

local fehler = 0
for _, datei in ipairs(liste) do
  write("Lade " .. datei .. " ... ")
  -- Zeitstempel gegen den Zwischenspeicher von GitHub
  local antwort = http.get(BASIS .. datei .. "?t=" .. os.epoch("utc"))
  if antwort then
    local inhalt = antwort.readAll()
    antwort.close()
    local f = fs.open(datei, "w")
    f.write(inhalt)
    f.close()
    print("ok")
  else
    printError("fehlgeschlagen")
    fehler = fehler + 1
  end
end

if fehler == 0 then
  print("Fertig. Programme ohne .lua starten, z. B. \"" .. liste[1]:gsub("%.lua$", "") .. "\".")
else
  printError(fehler .. " Datei(en) nicht geladen.")
end
