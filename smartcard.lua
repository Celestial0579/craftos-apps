-- smartcard.lua - Smartcard-Anmeldung mit NFC-Karten (Mod "Classic Peripherals")
--
-- Jede NFC-Karte hat einen eigenen Ed25519-Schluessel, den der Minecraft-Server
-- erzeugt und verwahrt. Lua bekommt nur die Unterschrift und den oeffentlichen
-- Schluessel zu sehen - die Karte laesst sich deshalb nicht per Software kopieren.
--
-- Ablauf Anmeldung:
--   1. DC schickt eine Zufalls-Challenge
--   2. Der NFC Reader geht in den Signiermodus, der Benutzer zieht die Karte durch
--   3. Die Karte unterschreibt "ad-login:v1:<domain>:<challenge>"
--   4. Der DC prueft Unterschrift (Cryptographic Accelerator) und PIN
--
-- Ausstellen (smartcard_admin): siehe S.ausstellen - dort wird der Schluessel
-- einmalig geschrieben und die Karte schreibgeschuetzt.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local krypto = require("ent_krypto")
local proto = require("ent_proto")

local S = {}
S.PIN_ITER = 400
S.SIGN_TIMEOUT = 25

-- Ersten NFC Reader suchen. Rueckgabe: peripheral, name
function S.leser(wunsch)
  if wunsch and peripheral.hasType(wunsch, "nfc_reader") then
    return peripheral.wrap(wunsch), wunsch
  end
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "nfc_reader") then
      return peripheral.wrap(n), n
    end
  end
  return nil, "Kein NFC Reader angeschlossen"
end

function S.verfuegbar()
  return (S.leser()) ~= nil
end

-- PIN-Verifier: an den oeffentlichen Schluessel der Karte gebunden. Der DC
-- speichert nur diesen Wert, die PIN selbst geht nie uebers Netz.
function S.pinVerifier(pin, pubHex, iter)
  return krypto.kdf(tostring(pin or ""), "ad-pin:" .. tostring(pubHex), iter or S.PIN_ITER)
end

function S.pinProof(pin, pubHex, iter, challenge)
  return krypto.hmacSha256(S.pinVerifier(pin, pubHex, iter), "ad-pin-proof:" .. tostring(challenge))
end

-- Leser in den Signiermodus setzen und auf das Durchziehen warten.
--   abbrechen(e, ...) -> true beendet das Warten (z. B. Taste fuer Passwort-Login)
-- Rueckgabe: signaturHex, pubHex | nil, "abbruch" / "zeit" / Fehlertext
function S.signiere(nachricht, opts)
  opts = opts or {}
  local reader, name = S.leser(opts.leser)
  if not reader then return nil, name end
  local ok, err = pcall(reader.sign, nachricht)
  if not ok then return nil, "NFC Reader: " .. tostring(err) end
  local timer = os.startTimer(opts.timeout or S.SIGN_TIMEOUT)
  while true do
    local e = table.pack(os.pullEvent())
    if e[1] == "nfc_sign" and e[2] == name then
      local sig, pub = e[3], e[4]
      if type(sig) == "string" and #sig == 64 and type(pub) == "string" and #pub == 32 then
        return krypto.toHex(sig), krypto.toHex(pub)
      end
    elseif e[1] == "timer" and e[2] == timer then
      pcall(reader.cancelSign)
      return nil, "zeit"
    elseif e[1] == "peripheral_detach" and e[2] == name then
      return nil, "NFC Reader wurde entfernt"
    elseif opts.abbrechen and opts.abbrechen(table.unpack(e, 1, e.n)) then
      pcall(reader.cancelSign)
      return nil, "abbruch"
    end
  end
end

-- Offenen Signier-/Schreibauftrag am Leser zuruecknehmen
function S.abbrechen(wunsch)
  local reader = S.leser(wunsch)
  if reader then
    pcall(reader.cancelSign)
  end
end

-- Karte ausstellen: frischen Schluessel (sicherer Zufall des Accelerators)
-- aufschreiben und die Karte dauerhaft schreibschuetzen.
--
-- Warum ein eigener Schluessel: Schreibt man ohne Schluessel, behaelt die
-- Karte einen evtl. vorher von jemand anderem gesetzten (bekannten) Schluessel.
-- Warum Schreibschutz: sonst koennte jeder Leser den Schluessel spaeter ersetzen.
-- Abfangen per Pocket Computer: Der Leser meldet dann kein "nfc_write" -
-- die Ausstellung bricht ab und der Schluessel wird verworfen.
-- Rueckgabe: erwarteterPubHex | nil, grund ("readonly", "zeit", Fehlertext)
function S.ausstellen(domain, uid, opts)
  opts = opts or {}
  local reader, name = S.leser(opts.leser)
  if not reader then return nil, name end
  local acc = krypto.beschleuniger()
  if not acc then return nil, "Zum Ausstellen wird ein Cryptographic Accelerator gebraucht" end
  local privat = acc.generatePrivateKey()
  local pub = krypto.toHex(acc.derivePublicKey(privat))
  local ok, err = pcall(reader.write, proto.scKartenDaten(domain, uid), "Smartcard " .. uid, true, privat)
  privat = nil
  if not ok then return nil, "NFC Reader: " .. tostring(err) end
  local timer = os.startTimer(opts.timeout or S.SIGN_TIMEOUT)
  while true do
    local e, a, b, c = os.pullEvent()
    if e == "nfc_write" and a == name then
      if b then return pub end
      return nil, (c == "read_only" or c == "readonly") and "readonly" or tostring(c)
    elseif e == "timer" and a == timer then
      pcall(reader.cancelWrite)
      return nil, "zeit"
    end
  end
end

-- Karteninhalt beim normalen Durchziehen (Leser im Ruhemodus)
-- Rueckgabe: domain, uid, pubHex  (nil, falls keine Smartcard dieses Systems)
function S.leseEreignis(e, name)
  if e[1] ~= "nfc_data" or (name and e[2] ~= name) then return nil end
  local domain, uid = proto.scLeseKartenDaten(e[3])
  if not domain then return nil end
  local pub = type(e[4]) == "string" and #e[4] == 32 and krypto.toHex(e[4]) or nil
  return domain, uid, pub
end

return S
