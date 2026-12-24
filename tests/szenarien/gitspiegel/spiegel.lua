-- Git-Spiegel git.mc 10.0.0.80 mit nachgebautem GitHub (Repo test/apps),
-- zugleich CA (Zertifikat fuer git.mc; die CA-Datei liegt fuer den Client auf
-- Diskette 1). Der Client steuert ueber Signaldateien auf der Diskette:
--   signal_b, signal_c   neuer Stand im Repo, danach sofort abgleichen
--   signal_abgleich      sofort abgleichen (ohne Aenderung im Repo)
--   signal_zurueck       Force-Push: der Zweig zeigt wieder auf Stand B
--   signal_d, signal_e   Stand D (Zeit in der Zukunft) auf B, dann Stand E
--   signal_f_kurz        Stand F, raw liefert hallo.lua einmal zu kurz
--   signal_objekt_kurz   Objekt <sha> (Inhalt der Datei) in der Ablage um
--                        ein Byte kuerzen; signal_objekt_heil stellt es her
--   signal_limit         GitHub meldet ab jetzt nur noch 1 freie Abfrage
-- /disk/spiegel_zaehler: Abfragen an GitHub (api, roh, nichtGeaendert), Ablage.
local T = require("t")
local G = require("githubmock")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.80")

shell.run("/Apps/tls_ca.lua", "init")
shell.run("/Apps/tls_ca.lua", "ausstellen", "/etc/tls_server.key", "git.mc", "10.0.0.80")

local gh = G.beispiel()
_G.http = gh:http()
T.datei("/etc/gitspiegel.cfg", { name = "git.mc", takt = 3600, versionen = 2,
  repos = { { repo = "test/apps", zweig = "main" } } })

local OBJEKTE = "/gitspiegel/test_apps_main/objekte"
local STAENDE = "/gitspiegel/test_apps_main/staende"
local start, ersterAbgleichMs = os.epoch("utc"), nil

local function schreibeGanz(pfad, wert)
  T.datei(pfad .. ".neu", wert)
  if fs.exists(pfad) then fs.delete(pfad) end
  fs.move(pfad .. ".neu", pfad)
end

local function zustand()
  if not ersterAbgleichMs and fs.exists(STAENDE) then ersterAbgleichMs = os.epoch("utc") - start end
  local n, bytes = 0, 0
  if fs.exists(OBJEKTE) then
    for _, name in ipairs(fs.list(OBJEKTE)) do
      n = n + 1
      bytes = bytes + fs.getSize(fs.combine(OBJEKTE, name))
    end
  end
  schreibeGanz("/disk/spiegel_zaehler", {
    api = gh.zaehler.api, roh = gh.zaehler.roh, nichtGeaendert = gh.zaehler.nichtGeaendert,
    objekte = n, objektBytes = bytes, frei = fs.getFreeSpace("/"), ersterAbgleichMs = ersterAbgleichMs,
  })
end

local function kontrolle()
  fs.copy("/etc/tls_ca.pub", "/disk/tls_ca.pub")
  schreibeGanz("/disk/commits", { a = gh.commitA })
  zustand()
  T.datei("/disk/spiegel_bereit", "ok")
  while true do
    if fs.exists("/disk/signal_b") then
      fs.delete("/disk/signal_b")
      G.mitB(gh)
      schreibeGanz("/disk/commits", { a = gh.commitA, b = gh.commitB })
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_c") then
      fs.delete("/disk/signal_c")
      G.mitC(gh)
      schreibeGanz("/disk/commits", { a = gh.commitA, b = gh.commitB, c = gh.commitC })
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_zurueck") then
      fs.delete("/disk/signal_zurueck")
      gh.kopf = gh.commitB
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_d") then
      fs.delete("/disk/signal_d")
      G.mitD(gh)
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_e") then
      fs.delete("/disk/signal_e")
      G.mitE(gh)
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_f_kurz") then
      fs.delete("/disk/signal_f_kurz")
      G.mitF(gh)
      gh.kurz = { ["hallo.lua"] = true }
      os.queueEvent("gitspiegel_jetzt")
    end
    for _, art in ipairs({ "kurz", "heil" }) do
      local signal = "/disk/signal_objekt_" .. art
      if fs.exists(signal) then
        local f = fs.open(signal, "r")
        local objekt = f.readAll():match("^%x+")
        f.close()
        local inhalt = gh.f["hallo.lua"]
        if objekt and objekt == G.sha("blob", inhalt) then
          -- "r" = ungepackt (siehe entpacke in gitspiegel.lua)
          T.datei(fs.combine(OBJEKTE, objekt), "r" .. (art == "kurz" and inhalt:sub(1, -2) or inhalt))
        end
        fs.delete(signal)
      end
    end
    if fs.exists("/disk/signal_limit") then
      fs.delete("/disk/signal_limit")
      gh.rest = 1
      os.queueEvent("gitspiegel_jetzt")
    end
    if fs.exists("/disk/signal_abgleich") then
      fs.delete("/disk/signal_abgleich")
      os.queueEvent("gitspiegel_jetzt")
    end
    zustand()
    sleep(0.3)
  end
end

parallel.waitForAny(function() shell.run("/Apps/gitspiegel.lua") end, kontrolle)
