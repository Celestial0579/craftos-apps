-- install.lua - holt den Updater nach /Apps und installiert Pakete
--
--   install                - Updater holen; beim ersten Start fragt er nach Paketen
--   install holz bergbau   - Updater holen und diese Pakete installieren
--   install alles          - alles
--
-- Danach reicht ueberall:  update   (Pakete: update liste)

local QUELLE = "https://raw.githubusercontent.com/Celestial0579/craftos-apps/main/update.lua"
local ZIEL = "/Apps/update.lua"
local args = { ... }

if not http then
  printError("HTTP ist in diesem Spiel/Server abgeschaltet - Installation nicht moeglich.")
  print("Ohne HTTP: die .lua-Dateien ins Fenster des Computers ziehen.")
  return
end

write("Lade den Updater ... ")
local antwort, fehler = http.get(QUELLE .. "?t=" .. os.epoch("utc"))
if not antwort then
  printError("fehlgeschlagen: " .. tostring(fehler))
  return
end
local inhalt = antwort.readAll()
antwort.close()
if not fs.exists("/Apps") then fs.makeDir("/Apps") end
local f = fs.open(ZIEL, "w")
f.write(inhalt)
f.close()
print("ok")

if #args > 0 then
  shell.run(ZIEL, "installiere", table.unpack(args))
else
  shell.run(ZIEL)
end

print("")
print("Kuenftig reicht ueberall:  update   (Pakete: update liste)")
print("Alte Kopien im Hauptverzeichnis entfernt:  update aufraeumen")
