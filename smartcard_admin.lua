-- smartcard_admin.lua - Ausstellen und Verwalten von Hardware-Smartcards
--
-- Aufruf:
--   smartcard_admin issue <uid> [laufwerk]
--   smartcard_admin info
--   smartcard_admin unlock <uid>
--   smartcard_admin revoke <uid>

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local ad = require("ad_client")
local sc = require("smartcard")

local args = { ... }

local function frage(text, verdeckt)
  write(text)
  return read(verdeckt and "*" or nil)
end

local function findeLaufwerk(wunsch)
  if wunsch and peripheral.hasType(wunsch, "drive") then return wunsch end
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "drive") and disk.hasData(n) then return n end
  end
end

local function adminLogin()
  if ad.isLoggedIn() then return true end
  local uid = frage("Admin-Benutzer [admin]: ")
  if uid == "" then uid = "admin" end
  local pw = frage("Passwort: ", true)
  local ok, err = ad.login(uid, pw)
  if not ok then printError(err); return false end
  return true
end

ip.starte(function()
  local cmd = (args[1] or ""):lower()

  if cmd == "info" then
    local cards = sc.findCards()
    if #cards == 0 then print("Keine Smartcard eingelegt."); return end
    for _, c in ipairs(cards) do
      print(string.format("Laufwerk %s | Disk-ID #%d | Benutzer: %s (%s)",
        c.side, c.diskId, c.card.uid, c.card.domain or "ad.local"))
    end
    return
  end

  if cmd == "issue" then
    local uid = args[2] or frage("Benutzer (UID): ")
    local side = findeLaufwerk(args[3])
    if not side then printError("Kein Diskettenlaufwerk mit eingelegter Diskette gefunden."); return end
    local pin1 = frage("Neue Smartcard-PIN: ", true)
    local pin2 = frage("PIN wiederholen: ", true)
    if pin1 == "" or pin1 ~= pin2 then printError("PINs stimmen nicht ueberein."); return end

    if not adminLogin() then return end
    print("Erzeuge kryptografisches Zertifikat ...")
    local prov, perr = sc.provision(side, uid, pin1, ad.ladeCfg().domain)
    if not prov then printError(perr); return end

    local res, rerr = ad.setSmartcard(prov.uid, prov.diskId, prov.cardPubHash)
    if res then
      print("Smartcard #" .. prov.diskId .. " fuer '" .. prov.uid .. "' ausgestellt und am DC registriert.")
    else
      printError("DC-Fehler: " .. tostring(rerr))
    end

  elseif cmd == "unlock" then
    if not adminLogin() then return end
    local uid = args[2] or frage("UID: ")
    local res, err = ad.unlockSmartcard(uid)
    if res then print("Smartcard entsperrt: " .. uid) else printError(err) end

  elseif cmd == "revoke" then
    if not adminLogin() then return end
    local uid = args[2] or frage("UID: ")
    local res, err = ad.removeSmartcard(uid)
    if res then print("Smartcard widerrufen: " .. uid) else printError(err) end

  else
    print("Verwendung:")
    print("  smartcard_admin issue <uid> [laufwerk]")
    print("  smartcard_admin info")
    print("  smartcard_admin unlock <uid>")
    print("  smartcard_admin revoke <uid>")
  end
end)
