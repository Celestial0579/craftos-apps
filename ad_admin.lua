-- ad_admin.lua - Verwaltungs-Werkzeug fuer AD-Benutzer, Service-Keys, Smartcards & GPOs
--
-- Aufruf: ad_admin [status|users|add <uid> <pass> [admin]|service <uid> <ziel.key>|gpo]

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
    local res, err = ad.listGpos()
    if not res then printError(err); return end
    for _, g in ipairs(res.gpos) do
      print(string.format("[%s] %s (Ziel: %s, Prio: %d)", g.id, g.name, g.target, g.priority or 100))
    end

  else
    print("Verwendung:")
    print("  ad_admin users")
    print("  ad_admin add <uid> <passwort> [admin]")
    print("  ad_admin del <uid>")
    print("  ad_admin service <uid> [/etc/ad_machine.key]")
    print("  ad_admin unlock-sc <uid>")
    print("  ad_admin gpo")
    print("  ad_admin status")
  end
end)
