-- install.lua - Uebergang: installiert jetzt alles ueber den Updater
--
-- Frueher hat "install <paket>" einzelne Programme ins aktuelle Verzeichnis
-- geladen. Jetzt gibt es nur noch den Updater: er haelt /Apps mit dem Repo
-- gleich (nur Geaendertes laden, Entferntes loeschen, Suchpfad einrichten).
--
--   install            - holt update.lua nach /Apps und startet es
--   (Paketnamen wie "install holz" werden ignoriert - es kommt immer alles)
--
-- Danach reicht ueberall:  update

local QUELLE = "https://raw.githubusercontent.com/Celestial0579/cc-turtles/main/update.lua"
local ZIEL = "/Apps/update.lua"

if not http then
  printError("HTTP ist in diesem Spiel/Server abgeschaltet - Installation nicht moeglich.")
  print("Ohne HTTP: die .lua-Dateien ins Fenster des Computers ziehen.")
  return
end

if ... then
  print("Hinweis: Pakete gibt es nicht mehr - der Updater installiert alles nach /Apps.")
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

shell.run(ZIEL)

-- alte Kopien von frueheren "install"-Aufrufen im Hauptverzeichnis?
print("")
print("Kuenftig reicht ueberall:  update")
print("Alte Kopien im Hauptverzeichnis entfernt:  update aufraeumen")
