-- smartcard_admin.lua - Ausstellen und Verwalten von NFC-Smartcards
--
-- Braucht einen NFC Reader (Classic Peripherals) am Computer.
-- Aufruf:
--   smartcard_admin issue <uid>
--   smartcard_admin info
--   smartcard_admin unlock <uid>
--   smartcard_admin revoke <uid>

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local ad = require("ad_client")
local proto = require("ent_proto")
local sc = require("smartcard")

local args = { ... }

local function frage(text, verdeckt)
  write(text)
  return read(verdeckt and "*" or nil)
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

local function ausstellen(uid)
  uid = tostring(uid or ""):lower()
  if not uid:match("^[%w_%-]+$") then printError("Ungueltige UID."); return end
  if not sc.verfuegbar() then printError("Kein NFC Reader angeschlossen."); return end

  local pin1 = frage("Neue Smartcard-PIN (mind. 4 Zeichen): ", true)
  local pin2 = frage("PIN wiederholen: ", true)
  if pin1 ~= pin2 then printError("PINs stimmen nicht ueberein."); return end
  if #pin1 < 4 then printError("PIN zu kurz."); return end

  if not adminLogin() then return end
  local beginn, berr = ad.scEnrollBegin(uid)
  if not beginn then printError("DC: " .. tostring(berr)); return end
  local domain = beginn.domain

  print("Schritt 1/2: Neue (leere) NFC-Karte an den Leser halten ...")
  local erwartet, aerr = sc.ausstellen(domain, uid)
  if not erwartet then
    if aerr == "readonly" then
      printError("Karte ist schon schreibgeschuetzt (bereits ausgestellt). Bitte neue Karte nehmen.")
    elseif aerr == "zeit" then
      printError("Zeit abgelaufen.")
    else
      printError(tostring(aerr))
    end
    return
  end

  print("Schritt 2/2: Karte noch einmal an den Leser halten ...")
  local sig, pub = sc.signiere(proto.scEnrollNachricht(domain, uid, beginn.nonce))
  if not sig then printError("Keine Unterschrift erhalten: " .. tostring(pub)); return end
  if pub ~= erwartet then
    printError("Das war eine andere Karte als in Schritt 1. Abbruch.")
    return
  end

  local res, rerr = ad.setSmartcard(uid, beginn.nonce, pub, sig, sc.pinVerifier(pin1, pub, beginn.pinIter))
  if res then
    print("Smartcard fuer '" .. uid .. "' ausgestellt (Kennung " .. pub:sub(1, 16) .. ").")
  else
    printError("DC-Fehler: " .. tostring(rerr))
  end
end

ip.starte(function()
  local cmd = (args[1] or ""):lower()

  if cmd == "info" then
    local reader, name = sc.leser()
    if not reader then printError(name); return end
    print("Karte an den Leser halten ...")
    local t = os.startTimer(20)
    while true do
      local e = table.pack(os.pullEvent())
      local domain, uid, pub = sc.leseEreignis(e, name)
      if domain then
        print("Benutzer: " .. uid .. " (" .. domain .. ")")
        print("Kennung:  " .. (pub and pub:sub(1, 16) or "kein Schluessel"))
        return
      elseif e[1] == "nfc_data" and e[2] == name then
        print("Keine Smartcard dieses Systems.")
        return
      elseif e[1] == "timer" and e[2] == t then
        print("Keine Karte erkannt.")
        return
      end
    end

  elseif cmd == "issue" then
    ausstellen(args[2] or frage("Benutzer (UID): "))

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
    print("  smartcard_admin issue <uid>")
    print("  smartcard_admin info")
    print("  smartcard_admin unlock <uid>")
    print("  smartcard_admin revoke <uid>")
  end
end)

