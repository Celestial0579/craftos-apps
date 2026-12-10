-- ad_admin.lua - Verwaltungs-Werkzeug fuer AD-Benutzer, Service-Keys, Smartcards & GPOs
--
-- Aufruf: ad_admin [status|users|add <uid> <pass> [admin]|service <uid> <ziel.key>|gpo ...]
--
-- GPOs:
--   ad_admin gpo                                 alle GPOs mit Einstellungen zeigen
--   ad_admin gpo set <id> [ziel] [prio] [schluessel=wert ...]
--   ad_admin gpo del <id>
-- ziel: all | user:<uid> | group:<gruppe> | computer:<id>
-- Gibt es die GPO schon, aendert "set" nur die genannten Werte.
-- "schluessel=" ohne Wert entfernt eine Einstellung. Beispiel (Kiosk fuer bob):
--   ad_admin gpo set kiosk user:bob 50 lockdown.disableShell=true lockdown.allowedApps=Dateien,Mail

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local krypto = require("ent_krypto")
local ad = require("ad_client")

local args = { ... }

local function frage(text, verdeckt)
  write(text)
  return read(verdeckt and "*" or nil)
end

-- ================= GPO-Einstellungen =================
-- Was sich per "schluessel=wert" setzen laesst (und wie der Wert gelesen wird)
local GPO_FELDER = {
  { "roamingProfile", "bool" },
  { "pathExtra", "liste" },
  { "netDrives", "laufwerke" },
  { "lockdown.disableTerminate", "bool" },
  { "lockdown.disableRun", "bool" },
  { "lockdown.disableLua", "bool" },
  { "lockdown.disableShell", "bool" },
  { "lockdown.allowedApps", "liste" },
}

local function gpoFeldArt(schluessel)
  for _, f in ipairs(GPO_FELDER) do
    if f[1] == schluessel then return f[2] end
  end
end

local function kommaListe(text)
  local t = {}
  for teil in text:gmatch("[^,]+") do
    teil = teil:match("^%s*(.-)%s*$")
    if teil ~= "" then t[#t + 1] = teil end
  end
  return t
end

-- Rueckgabe: ok, wert (wert = nil entfernt die Einstellung)
local function gpoWert(art, text)
  if text == "" then return true, nil end
  if art == "bool" then
    local w = text:lower()
    if w == "true" or w == "ja" or w == "1" then return true, true end
    if w == "false" or w == "nein" or w == "0" then return true, false end
    return false
  elseif art == "liste" then
    return true, kommaListe(text)
  elseif art == "laufwerke" then
    -- public:Public,profiles:Home
    local t = {}
    for _, e in ipairs(kommaListe(text)) do
      local share, label = e:match("^([%w_%-]+):?(.*)$")
      if not share then return false end
      t[#t + 1] = { share = share, label = label ~= "" and label or share }
    end
    return true, t
  end
  return false
end

local function gueltigesZiel(ziel)
  return ziel == "all" or ziel:match("^user:[%w_%-]+$") ~= nil or ziel:match("^group:.+$") ~= nil
    or ziel:match("^computer:%d+$") ~= nil
end

local function wertText(v)
  if type(v) ~= "table" then return tostring(v) end
  local teile = {}
  for _, e in ipairs(v) do
    teile[#teile + 1] = type(e) == "table" and (tostring(e.share) .. ":" .. tostring(e.label)) or tostring(e)
  end
  return table.concat(teile, ",")
end

-- Einstellungen als "schluessel=wert"-Zeilen (gleiche Schreibweise wie bei "set")
local function gpoZeilen(settings)
  local zeilen = {}
  if type(settings) ~= "table" then return zeilen end
  for _, f in ipairs(GPO_FELDER) do
    local oben, unten = f[1]:match("^(%w+)%.(%w+)$")
    local v
    if oben then
      v = type(settings[oben]) == "table" and settings[oben][unten] or nil
    else
      v = settings[f[1]]
    end
    if v ~= nil then zeilen[#zeilen + 1] = f[1] .. "=" .. wertText(v) end
  end
  return zeilen
end

local function setzeGpoWert(settings, schluessel, wert)
  local oben, unten = schluessel:match("^(%w+)%.(%w+)$")
  if oben then
    if type(settings[oben]) ~= "table" then settings[oben] = {} end
    settings[oben][unten] = wert
  else
    settings[schluessel] = wert
  end
end

local function sicherLogin()
  if ad.isLoggedIn() then return true end
  local uid = frage("Admin-Benutzer [admin]: ")
  if uid == "" then uid = "admin" end
  local pw = frage("Passwort: ", true)
  local ok, err = ad.login(uid, pw)
  if not ok then
    printError("Login fehlgeschlagen: " .. tostring(err))
    return false
  end
  return true
end

ip.starte(function()
  local cmd = (args[1] or ""):lower()

  if cmd == "status" then
    local s = ad.getSession()
    if not s then
      print("Nicht angemeldet.")
    else
      print("Angemeldet als: " .. s.user.uid .. " (" .. s.authMode .. ")")
      print("Gruppen: " .. table.concat(s.user.groups or {}, ", "))
    end
    return
  end

  if not sicherLogin() then return end

  if cmd == "users" or cmd == "liste" then
    local res, err = ad.search("")
    if not res then printError(err); return end
    for _, u in ipairs(res.entries) do
      local sc = u.smartcard and (" [SC " .. tostring(u.smartcard.fingerprint):sub(1, 8) .. (u.smartcard.enabled and "" or " GESPERRT") .. "]") or ""
      local dis = u.disabled and " [DEAKTIVIERT]" or ""
      print(string.format("%-12s %-20s (%s)%s%s", u.uid, u.displayName or "", table.concat(u.groups or {}, ","), sc, dis))
    end

  elseif cmd == "add" then
    local uid = args[2] or frage("UID: ")
    local pw = args[3] or frage("Passwort: ", true)
    local gruppe = (args[4] == "admin") and { "Domain Admins", "Domain Users" } or { "Domain Users" }
    local res, err = ad.upsertUser({ uid = uid, password = pw, groups = gruppe })
    if res then print("Benutzer gespeichert: " .. res.user.uid) else printError(err) end

  elseif cmd == "del" then
    local uid = args[2] or frage("UID loeschen: ")
    local res, err = ad.deleteUser(uid)
    if res then print("Geloescht: " .. uid) else printError(err) end

  elseif cmd == "service" then
    local uid = args[2] or frage("Service-UID (z. B. turtle1): ")
    local ziel = args[3] or "/etc/ad_machine.key"
    local secret = krypto.randomHex(24)
    local salt = krypto.randomHex(8)
    local passHash = krypto.kdf(secret, salt, 200)
    local res, err = ad.upsertUser({
      uid = uid,
      salt = salt,
      passHash = passHash,
      groups = { "Turtles", "Domain Users" },
      isService = true,
    })
    if not res then printError(err); return end
    local dir = fs.getDir(ziel)
    if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
    local f = fs.open(ziel, "w")
    f.write(textutils.serialize({ uid = uid, passHash = passHash }))
    f.close()
    print("Service-Account '" .. uid .. "' angelegt, Key gespeichert unter " .. ziel)

  elseif cmd == "unlock-sc" then
    local uid = args[2] or frage("UID: ")
    local res, err = ad.unlockSmartcard(uid)
    if res then print("Smartcard entsperrt fuer: " .. uid) else printError(err) end

  elseif cmd == "gpo" then
    local unter = (args[2] or "list"):lower()
    if unter == "list" or unter == "liste" then
      local res, err = ad.listGpos()
      if not res then printError(err); return end
      for _, g in ipairs(res.gpos) do
        print(string.format("[%s] %s (Ziel: %s, Prio: %d)", tostring(g.id), tostring(g.name or g.id),
          tostring(g.target or "all"), tonumber(g.priority) or 100))
        for _, z in ipairs(gpoZeilen(g.settings)) do print("    " .. z) end
      end

    elseif unter == "set" then
      -- Positionen (id, ziel, prio) und "schluessel=wert" trennen
      local pos, werte = {}, {}
      for i = 3, #args do
        local k, v = args[i]:match("^([%w%.]+)=(.*)$")
        if k then werte[#werte + 1] = { k, v } else pos[#pos + 1] = args[i] end
      end
      local gid, ziel, prio = pos[1], pos[2], pos[3]
      if not gid or not gid:match("^[%w_%-]+$") then
        printError("GPO-ID fehlt oder ungueltig (erlaubt: Buchstaben, Ziffern, _ und -)")
        return
      end
      if ziel and not gueltigesZiel(ziel) then
        printError("Ziel ungueltig: all, user:<uid>, group:<gruppe> oder computer:<id>")
        return
      end
      if prio and not tonumber(prio) then printError("Prioritaet muss eine Zahl sein"); return end
      local res, err = ad.listGpos()
      if not res then printError(err); return end
      local pol
      for _, g in ipairs(res.gpos) do
        if g.id == gid then pol = g end
      end
      pol = pol or { id = gid, name = gid, target = "all", priority = 100 }
      if type(pol.settings) ~= "table" then pol.settings = {} end
      pol.target = ziel or pol.target
      pol.priority = tonumber(prio) or pol.priority
      for _, kw in ipairs(werte) do
        if kw[1] == "name" then
          pol.name = kw[2] ~= "" and kw[2] or gid
        else
          local art = gpoFeldArt(kw[1])
          if not art then printError("Unbekannte Einstellung: " .. kw[1]); return end
          local ok, wert = gpoWert(art, kw[2])
          if not ok then printError("Ungueltiger Wert fuer " .. kw[1] .. ": " .. kw[2]); return end
          setzeGpoWert(pol.settings, kw[1], wert)
        end
      end
      local ok, fehler = ad.setGpo(pol)
      if not ok then printError(fehler); return end
      print(string.format("GPO gespeichert: [%s] (Ziel: %s, Prio: %d)", gid, pol.target, tonumber(pol.priority) or 100))
      for _, z in ipairs(gpoZeilen(pol.settings)) do print("    " .. z) end
      print("Gilt ab der naechsten Anmeldung bzw. Token-Erneuerung.")

    elseif unter == "del" then
      local gid = args[3] or frage("GPO-ID loeschen: ")
      local res, err = ad.deleteGpo(gid)
      if res then print("GPO geloescht: " .. gid) else printError(err) end

    else
      printError("Unbekannt: gpo " .. unter .. " (list, set, del)")
    end

  else
    print("Verwendung:")
    print("  ad_admin users")
    print("  ad_admin add <uid> <passwort> [admin]")
    print("  ad_admin del <uid>")
    print("  ad_admin service <uid> [/etc/ad_machine.key]")
    print("  ad_admin unlock-sc <uid>")
    print("  ad_admin gpo [list]")
    print("  ad_admin gpo set <id> [ziel] [prio] [schluessel=wert ...]")
    print("  ad_admin gpo del <id>")
    print("  ad_admin status")
  end
end)
