-- smartcard.lua - Hardware-Smartcard-2FA ueber lokale Floppy Disks
--
-- Bindet ein PIN-geschuetztes Secret an die unveraenderliche disk.getID(side).

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local krypto = require("ent_krypto")

local S = {}
local CARD_FILE = ".smartcard"
local CARD_ITER = 400

function S.findCards()
  local found = {}
  for _, side in ipairs(peripheral.getNames()) do
    if peripheral.hasType(side, "drive") and disk.hasData(side) then
      local id = disk.getID(side)
      local mp = disk.getMountPath(side)
      if id and mp then
        local pfad = fs.combine(mp, CARD_FILE)
        if fs.exists(pfad) and not fs.isDir(pfad) then
          local f = fs.open(pfad, "r")
          local card = textutils.unserialize(f.readAll() or "")
          f.close()
          if type(card) == "table" and tonumber(card.diskId) == tonumber(id) and card.uid then
            found[#found + 1] = {
              side = side,
              mountPath = mp,
              diskId = id,
              card = card,
            }
          end
        end
      end
    end
  end
  return found
end

function S.unlockCard(entry, pin)
  if type(entry) ~= "table" or type(entry.card) ~= "table" then
    return nil, "Keine gueltige Smartcard"
  end
  local card = entry.card
  if tonumber(card.diskId) ~= tonumber(disk.getID(entry.side)) then
    return nil, "Hardware-ID stimmt nicht"
  end
  local keyHex = krypto.kdf(tostring(pin or ""), tostring(card.salt) .. ":" .. tostring(card.diskId), card.iter or CARD_ITER)
  local encBytes = krypto.fromHex(card.encSecret or "")
  local secret = krypto.xorCrypt(encBytes, keyHex)
  local expectedMac = krypto.hmacSha256(keyHex, tostring(card.uid) .. ":" .. tostring(card.diskId) .. ":" .. secret)
  if not krypto.constEq(expectedMac, card.mac or "") then
    return nil, "Falsche PIN"
  end
  return secret
end

function S.provision(side, uid, pin, domain)
  if not peripheral.hasType(side, "drive") or not disk.hasData(side) then
    return nil, "Keine Diskette in Laufwerk '" .. tostring(side) .. "'"
  end
  local id = disk.getID(side)
  local mp = disk.getMountPath(side)
  if not id or not mp then return nil, "Diskette hat keine ID" end

  uid = tostring(uid):lower()
  local secret = krypto.randomHex(32)
  local salt = krypto.randomHex(8)
  local keyHex = krypto.kdf(tostring(pin or ""), salt .. ":" .. tostring(id), CARD_ITER)
  local encSecret = krypto.toHex(krypto.xorCrypt(secret, keyHex))
  local mac = krypto.hmacSha256(keyHex, uid .. ":" .. tostring(id) .. ":" .. secret)

  local card = {
    version = 1,
    uid = uid,
    domain = domain or "ad.local",
    diskId = id,
    salt = salt,
    iter = CARD_ITER,
    encSecret = encSecret,
    mac = mac,
  }
  local f = fs.open(fs.combine(mp, CARD_FILE), "w")
  f.write(textutils.serialize(card))
  f.close()
  pcall(disk.setLabel, side, "Smartcard: " .. uid)

  local cardPubHash = krypto.sha256(secret .. ":" .. tostring(id), 0)
  return {
    diskId = id,
    cardPubHash = cardPubHash,
    uid = uid,
  }
end

return S
