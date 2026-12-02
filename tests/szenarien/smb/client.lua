-- Test-Client 10.0.0.100: Handles und Datei-Locks am Fileserver
--   * verlaengert werden nur die Locks offener Handles; liegengelassene,
--     unbenutzte, abgebrochene und verwaiste Handles geben die Datei frei
--   * abgebrochenes Schreiben laesst die alte Datei stehen (nie leer/halb)
-- Server: lockTtl = 3 s. Client: handleLeerlauf = 6 s. "bob" ist ein
-- zweiter Benutzer, der direkt per RPC zugreift (wie ein anderer Rechner).
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.100")
T.datei("/etc/ad.cfg", { domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 })
T.datei("/etc/smb.cfg", { domain = "ad.local", host = "smb.ad.local", port = 445, handleLeerlauf = 6 })

local ip = require("ipstack")
local proto = require("ent_proto")
local krypto = require("ent_krypto")
local ad = require("ad_client")

-- Anmeldung per RPC (ohne ad_client, der haelt die Sitzung von alice)
local function anmeldung(uid, pw)
  local ch = proto.rpcCall(ip, "dc.ad.local", 389, { op = "auth_challenge", uid = uid, computerId = os.getComputerID() }, 10)
  if not (ch and ch.ok) then return nil end
  local ph = krypto.kdf(pw, ch.salt, ch.iter)
  local r = proto.rpcCall(ip, "dc.ad.local", 389, { op = "auth_verify", uid = uid, computerId = os.getComputerID(),
    mode = "password", challenge = ch.challenge, proof = krypto.hmacSha256(ph, ch.challenge) }, 10)
  return r and r.ok and r.token or nil
end

local bob
local function alsBob(req)
  req.token = bob
  return proto.rpcCall(ip, "smb.ad.local", 445, req, 10)
end
local function alsAlice(req)
  req.token = ad.getToken()
  return proto.rpcCall(ip, "smb.ad.local", 445, req, 10)
end
-- bob oeffnet zum Schreiben und schliesst gleich wieder, ohne zu speichern
local function bobKannSchreiben(pfad)
  local r = alsBob({ op = "smb_open", path = pfad, mode = "w" })
  if r and r.ok then alsBob({ op = "smb_close", handle = r.handle, verwerfen = true }) end
  return r ~= nil and r.ok == true, r and r.err
end
local function gesperrt(pfad)
  local r = alsBob({ op = "smb_stat", path = pfad })
  return r ~= nil and r.ok and r.locked == true
end
-- Inhalt am Server (als bob gelesen); nil, solange alice exklusiv sperrt
local function inhalt(pfad)
  local r = alsBob({ op = "smb_open", path = pfad, mode = "r" })
  if not (r and r.ok) then return nil end
  local c = alsBob({ op = "smb_read_chunk", handle = r.handle, offset = 0, length = 4096 })
  alsBob({ op = "smb_close", handle = r.handle })
  return c and c.ok and krypto.b64Decode(c.data_b64 or "") or nil
end
local function schreibe(pfad, text)
  local f = assert(fs.open(pfad, "w"))
  f.write(text)
  f.close()
end

ip.starte(function()
  T.lauf(function()
    T.warteBis(function() return ip.aufloesen("_ldap._tcp.ad.local", "SRV") ~= nil end, 60)
    T.warteBis(function() return ip.aufloesen("_smb._tcp.ad.local", "SRV") ~= nil end, 30)
    local ok, err
    T.warteBis(function() ok, err = ad.login("alice", "alicepw"); return ok end, 30)
    T.check("Anmeldung alice", ok, err)
    T.warteBis(function() bob = anmeldung("bob", "bobpw"); return bob end, 30)
    T.check("Anmeldung bob (zweiter Benutzer)", bob ~= nil)
    local smb = require("smb_client")
    smb.install()
    ip.prozess(smb.daemon, "smb")   -- wie im Desktop

    -- ===== Normal: Schreiben, Anhaengen =====
    schreibe("/net/public/anhang.txt", "eins")
    local fa = fs.open("/net/public/anhang.txt", "a")
    fa.write("zwei")
    fa.close()
    T.check("Anhaengen: alter Inhalt bleibt, neuer kommt dazu", inhalt("public/anhang.txt") == "einszwei",
      inhalt("public/anhang.txt"))

    -- ===== Offenes Handle: Lock wird verlaengert, solange es offen ist =====
    schreibe("/net/public/offen.txt", "alt-o")
    local h = fs.open("/net/public/offen.txt", "w")
    h.write("x")
    h.flush()
    local stO = alsBob({ op = "smb_stat", path = "public/offen.txt" })
    T.check("Offenes Handle: alte Datei bleibt sichtbar, bis close speichert",
      stO and stO.ok and stO.size == #"alt-o", stO and stO.size)
    sleep(4.5)   -- laenger als lockTtl, kuerzer als handleLeerlauf
    local bobOk, bobErr = bobKannSchreiben("public/offen.txt")
    T.check("Offenes Handle: Lock ueber die Lock-Zeit hinaus verlaengert", not bobOk, bobErr)
    h.write("y")
    local okC, errC = pcall(h.close)
    T.check("Offenes Handle: close speichert", okC and inhalt("public/offen.txt") == "xy", errC)

    -- ===== Verwaister Lock: niemand verlaengert ihn (Rechner weg) =====
    -- Handle direkt per RPC mit dem Token von alice - der Daemon von alice
    -- kennt es nicht und darf es deshalb nicht verlaengern. Ein offenes
    -- Lese-Handle sorgt dafuer, dass der Daemon dabei jede Sekunde
    -- verlaengert (nur dessen Lock).
    schreibe("/net/public/verwaist.txt", "alt-w")
    local hBleibt = fs.open("/net/public/anhang.txt", "r")
    local roh = alsAlice({ op = "smb_open", path = "public/verwaist.txt", mode = "w" })
    alsAlice({ op = "smb_write_chunk", handle = roh and roh.handle, data_b64 = krypto.b64Encode("halb") })
    T.check("Verwaister Lock: gesetzt", roh and roh.ok and gesperrt("public/verwaist.txt"))
    local t0 = os.clock()
    local frei = T.warteBis(function() return not gesperrt("public/verwaist.txt") end, 10)
    local dauer = os.clock() - t0
    -- frei nach lockTtl (3 s) - nicht erst, wenn das Lese-Handle nach dem
    -- Leerlauf-Limit (6 s) wegfaellt und der Daemon nichts mehr verlaengert
    T.check("Verwaister Lock: zweiter Schreiber kommt nach lockTtl dran",
      frei and dauer >= 1.5 and dauer < 5.5 and bobKannSchreiben("public/verwaist.txt"),
      string.format("%.1f s", dauer))
    T.check("Verwaister Lock: alte Datei unveraendert", inhalt("public/verwaist.txt") == "alt-w",
      inhalt("public/verwaist.txt"))
    local spaet = alsAlice({ op = "smb_close", handle = roh and roh.handle })
    T.check("Verwaister Lock: spaetes close meldet Fehler statt Erfolg", spaet and not spaet.ok, spaet and spaet.err)
    T.check("Verwaister Lock: das offene Handle daneben blieb gesperrt und lesbar",
      gesperrt("public/anhang.txt") and hBleibt.readAll() == "einszwei")
    hBleibt.close()

    -- ===== Liegengelassenes Handle (Programm beendet, kein close) =====
    schreibe("/net/public/vergessen.txt", "alt-v")
    local function liegenLassen()
      local f = fs.open("/net/public/vergessen.txt", "w")
      f.write("halb")
      f.flush()
    end
    liegenLassen()
    T.check("Liegengelassen: Datei zunaechst gesperrt", not bobKannSchreiben("public/vergessen.txt"))
    if collectgarbage then collectgarbage("collect") end
    -- Die Wartung merkt das und laesst das Handle verwerfen - vor dem
    -- Leerlauf-Limit von 6 s
    frei = T.warteBis(function() return not gesperrt("public/vergessen.txt") end, 4)
    T.check("Liegengelassen: Datei nach der Garbage Collection wieder frei",
      frei and bobKannSchreiben("public/vergessen.txt"))
    T.check("Liegengelassen: alte Datei unveraendert", inhalt("public/vergessen.txt") == "alt-v",
      inhalt("public/vergessen.txt"))

    -- ===== Unbenutztes Handle: nach handleLeerlauf keine Verlaengerung =====
    schreibe("/net/public/leerlauf.txt", "alt-l")
    local hl = fs.open("/net/public/leerlauf.txt", "w")
    hl.write("z")
    hl.flush()
    t0 = os.clock()
    frei = T.warteBis(function() return not gesperrt("public/leerlauf.txt") end, 14)
    dauer = os.clock() - t0
    T.check("Leerlauf: Datei frei, aber erst nach handleLeerlauf",
      frei and dauer >= 5.5 and bobKannSchreiben("public/leerlauf.txt"), string.format("%.1f s", dauer))
    local okL, errL = pcall(hl.write, "mehr")
    T.check("Leerlauf: Programm erfaehrt es beim naechsten Zugriff",
      not okL and tostring(errL):find("unbenutzt", 1, true) ~= nil, errL)
    T.check("Leerlauf: alte Datei unveraendert", inhalt("public/leerlauf.txt") == "alt-l",
      inhalt("public/leerlauf.txt"))

    -- ===== Strg+T waehrend smb_open =====
    schreibe("/net/public/abbruch.txt", "alt-b")
    smb.wartung()
    smb.clearCache()
    fs.exists("/net/public/abbruch.txt")             -- Verbindung steht
    local co = coroutine.create(function() return fs.open("/net/public/abbruch.txt", "w") end)
    coroutine.resume(co)                              -- smb_open ist raus
    local okA, errA = coroutine.resume(co, "terminate")
    T.check("Abbruch beim Oeffnen: Strg+T kommt durch",
      not okA and tostring(errA):find("Terminated", 1, true) ~= nil, errA)
    -- Der Server legt Handle und Lock trotzdem an ...
    local angelegt = T.warteBis(function() return gesperrt("public/abbruch.txt") end, 5)
    T.check("Abbruch beim Oeffnen: Server hat Handle und Lock angelegt", angelegt)
    -- ... die naechste Wartung verwirft es ueber seine Kennung (ref)
    smb.wartung()
    T.check("Abbruch beim Oeffnen: verworfen, Datei sofort wieder frei", not gesperrt("public/abbruch.txt"))
    T.check("Abbruch beim Oeffnen: alte Datei unveraendert", inhalt("public/abbruch.txt") == "alt-b",
      inhalt("public/abbruch.txt"))

    -- ===== Zeitlimit zwischen smb_open und smb_close (Profil-Upload) =====
    schreibe("/net/public/profil.cfg", "alter Stand")
    local okZ, errZ = smb.mitZeitlimit(1, function()
      local f = fs.open("/net/public/profil.cfg", "w")
      f.write("neuer Stand, erste Haelfte")
      f.flush()
      sleep(1.5)                                      -- Zeitbudget ist um
      f.write(", zweite Haelfte")
      f.close()
    end)
    T.check("Zeitlimit: Hochladen bricht mit Fehler ab", not okZ, errZ)
    local alt
    T.warteBis(function() alt = inhalt("public/profil.cfg"); return alt end, 4)
    T.check("Zeitlimit: alte Datei bleibt (nicht leer, nicht halb)", alt == "alter Stand", alt)
    local okN, errN = pcall(schreibe, "/net/public/profil.cfg", "neuer Stand")
    T.check("Zeitlimit: naechstes Hochladen klappt sofort", okN and inhalt("public/profil.cfg") == "neuer Stand", errN)

    -- ===== Schreiben auf ein Verzeichnis =====
    fs.makeDir("/net/public/ordner")
    schreibe("/net/public/ordner/drin.txt", "drin")
    local fD, errD = fs.open("/net/public/ordner", "w")
    T.check("Verzeichnis: Oeffnen zum Schreiben abgelehnt", fD == nil, errD)
    T.check("Verzeichnis: Inhalt unversehrt", inhalt("public/ordner/drin.txt") == "drin")

    -- ===== Temporaere Dateien offener Schreib-Handles =====
    local hT = fs.open("/net/public/neu-temp.txt", "w")
    hT.write("t")
    hT.flush()
    smb.clearCache()
    local namen = fs.list("/net/public")
    local sichtbar = false
    for _, n in ipairs(namen) do
      if n:find("~smb", 1, true) then sichtbar = true end
    end
    T.check("Temporaere Datei: nicht in der Liste (auch kein Rest vom Serverstart)", not sichtbar,
      table.concat(namen, ","))
    local rT = alsBob({ op = "smb_open", path = "public/.~smb-h_1-neu-temp.txt", mode = "r" })
    T.check("Temporaere Datei: per Pfad nicht erreichbar", rT and not rT.ok and rT.code == "ERR_FORBIDDEN",
      rT and rT.err)
    hT.close()
    T.check("Temporaere Datei: close macht daraus die Zieldatei", inhalt("public/neu-temp.txt") == "t")

    -- ===== Sperren/Abmelden gibt alle Handles frei =====
    local hR = fs.open("/net/public/anhang.txt", "w")
    hR.write("nie gespeichert")
    hR.flush()
    smb.releaseAllLocks()
    T.check("Freigeben: Datei sofort frei", bobKannSchreiben("public/anhang.txt"))
    local okR = pcall(hR.write, "x")
    T.check("Freigeben: Handle danach geschlossen", not okR)
    T.check("Freigeben: nicht gespeichert, alte Datei bleibt", inhalt("public/anhang.txt") == "einszwei",
      inhalt("public/anhang.txt"))
  end)
end)
