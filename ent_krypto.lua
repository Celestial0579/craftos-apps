-- ent_krypto.lua - Krypto-Basis (SHA-256, HMAC, KDF, Base64, Zufall) fuer CraftOS 1.9
--
-- Reines Lua mit bit32 und kooperativem Yielding gegen "Too long without yielding".

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local M = {}

local band = bit32.band
local bor = bit32.bor
local bxor = bit32.bxor
local rrotate = bit32.rrotate
local rshift = bit32.rshift
local lshift = bit32.lshift

local K = {
  0x428a2f98, 0x71374491, 0xb5c0fbcf, 0xe9b5dba5, 0x3956c25b, 0x59f111f1, 0x923f82a4, 0xab1c5ed5,
  0xd807aa98, 0x12835b01, 0x243185be, 0x550c7dc3, 0x72be5d74, 0x80deb1fe, 0x9bdc06a7, 0xc19bf174,
  0xe49b69c1, 0xefbe4786, 0x0fc19dc6, 0x240ca1cc, 0x2de92c6f, 0x4a7484aa, 0x5cb0a9dc, 0x76f988da,
  0x983e5152, 0xa831c66d, 0xb00327c8, 0xbf597fc7, 0xc6e00bf3, 0xd5a79147, 0x06ca6351, 0x14292967,
  0x27b70a85, 0x2e1b2138, 0x4d2c6dfc, 0x53380d13, 0x650a7354, 0x766a0abb, 0x81c2c92e, 0x92722c85,
  0xa2bfe8a1, 0xa81a664b, 0xc24b8b70, 0xc76c51a3, 0xd192e819, 0xd6990624, 0xf40e3585, 0x106aa070,
  0x19a4c116, 0x1e376c08, 0x2748774c, 0x34b0bcb5, 0x391c0cb3, 0x4ed8aa4a, 0x5b9cca4f, 0x682e6ff3,
  0x748f82ee, 0x78a5636f, 0x84c87814, 0x8cc70208, 0x90befffa, 0xa4506ceb, 0xbef9a3f7, 0xc67178f2,
}

local H0 = {
  0x6a09e667, 0xbb67ae85, 0x3c6ef372, 0xa54ff53a,
  0x510e527f, 0x9b05688c, 0x1f83d9ab, 0x5be0cd19,
}

function M.yield()
  if os and os.queueEvent and os.pullEvent then
    os.queueEvent("ent_yield")
    os.pullEvent("ent_yield")
  end
end

local function be32(n)
  return string.char(
    band(rshift(n, 24), 0xff),
    band(rshift(n, 16), 0xff),
    band(rshift(n, 8), 0xff),
    band(n, 0xff)
  )
end

local function readBe32(s, i)
  local a, b, c, d = s:byte(i, i + 3)
  return ((a * 256 + b) * 256 + c) * 256 + d
end

local function hexVonBytes(s)
  local t = {}
  for i = 1, #s do
    t[i] = string.format("%02x", s:byte(i))
  end
  return table.concat(t)
end

local function bytesVonHex(h)
  return (h:gsub("(%x%x)", function(c) return string.char(tonumber(c, 16)) end))
end

M.toHex = hexVonBytes
M.fromHex = bytesVonHex

function M.sha256Raw(msg, yieldEvery)
  msg = tostring(msg or "")
  local len = #msg
  local bitLenHi = math.floor(len / 0x20000000)
  local bitLenLo = (len * 8) % 4294967296
  local padLen = (55 - len) % 64
  msg = msg .. "\128" .. string.rep("\0", padLen) .. be32(bitLenHi) .. be32(bitLenLo)

  local h1, h2, h3, h4, h5, h6, h7, h8 = H0[1], H0[2], H0[3], H0[4], H0[5], H0[6], H0[7], H0[8]
  local w = {}
  local blockCount = #msg / 64
  local yEvery = yieldEvery or 128

  for blk = 0, blockCount - 1 do
    if yEvery > 0 and blk > 0 and blk % yEvery == 0 then M.yield() end
    local base = blk * 64 + 1
    for i = 1, 16 do
      w[i] = readBe32(msg, base + (i - 1) * 4)
    end
    for i = 17, 64 do
      local v15 = w[i - 15]
      local s0 = bxor(rrotate(v15, 7), rrotate(v15, 18), rshift(v15, 3))
      local v2 = w[i - 2]
      local s1 = bxor(rrotate(v2, 17), rrotate(v2, 19), rshift(v2, 10))
      w[i] = (w[i - 16] + s0 + w[i - 7] + s1) % 4294967296
    end

    local a, b, c, d, e, f, g, h = h1, h2, h3, h4, h5, h6, h7, h8
    for i = 1, 64 do
      local S1 = bxor(rrotate(e, 6), rrotate(e, 11), rrotate(e, 25))
      local ch = bxor(band(e, f), band(bit32.bnot(e), g))
      local temp1 = (h + S1 + ch + K[i] + w[i]) % 4294967296
      local S0 = bxor(rrotate(a, 2), rrotate(a, 13), rrotate(a, 22))
      local maj = bxor(band(a, b), band(a, c), band(b, c))
      local temp2 = (S0 + maj) % 4294967296

      h = g
      g = f
      f = e
      e = (d + temp1) % 4294967296
      d = c
      c = b
      b = a
      a = (temp1 + temp2) % 4294967296
    end

    h1 = (h1 + a) % 4294967296
    h2 = (h2 + b) % 4294967296
    h3 = (h3 + c) % 4294967296
    h4 = (h4 + d) % 4294967296
    h5 = (h5 + e) % 4294967296
    h6 = (h6 + f) % 4294967296
    h7 = (h7 + g) % 4294967296
    h8 = (h8 + h) % 4294967296
  end

  return be32(h1) .. be32(h2) .. be32(h3) .. be32(h4)
      .. be32(h5) .. be32(h6) .. be32(h7) .. be32(h8)
end

function M.sha256(msg, yieldEvery)
  return hexVonBytes(M.sha256Raw(msg, yieldEvery))
end

function M.hmacSha256Raw(key, msg)
  key = tostring(key or "")
  if #key > 64 then key = M.sha256Raw(key, 0) end
  if #key < 64 then key = key .. string.rep("\0", 64 - #key) end
  local oKey, iKey = {}, {}
  for i = 1, 64 do
    local b = key:byte(i)
    oKey[i] = string.char(bxor(b, 0x5c))
    iKey[i] = string.char(bxor(b, 0x36))
  end
  local inner = M.sha256Raw(table.concat(iKey) .. tostring(msg or ""), 0)
  return M.sha256Raw(table.concat(oKey) .. inner, 0)
end

function M.hmacSha256(key, msg)
  return hexVonBytes(M.hmacSha256Raw(key, msg))
end

-- Kooperatives Key-Stretching (PBKDF2-artig)
function M.kdf(secret, salt, iter)
  iter = tonumber(iter) or 200
  local cur = M.hmacSha256Raw(tostring(secret or ""), tostring(salt or ""))
  for i = 1, iter do
    if i % 16 == 0 then M.yield() end
    cur = M.hmacSha256Raw(cur, tostring(salt or "") .. ":" .. tostring(i))
  end
  return hexVonBytes(cur)
end

function M.constEq(a, b)
  if type(a) ~= "string" or type(b) ~= "string" then return false end
  local diff = bxor(#a, #b)
  local n = math.min(#a, #b)
  for i = 1, n do
    diff = bor(diff, bxor(a:byte(i), b:byte(i)))
  end
  return diff == 0
end

-- Cryptographic Accelerator (Classic Peripherals), falls angeschlossen
function M.beschleuniger()
  if not (peripheral and peripheral.getNames) then return nil end
  for _, n in ipairs(peripheral.getNames()) do
    if peripheral.hasType(n, "cryptographic_accelerator") then
      return peripheral.wrap(n), n
    end
  end
end

-- Zufall: bevorzugt sicherer Zufall des Accelerators (SecureRandom auf dem
-- Server). Sonst ein verketteter Pool aus Zeit, Zaehler und math.random -
-- jede Ausgabe fliesst in den Pool zurueck, damit sich Werte nicht wiederholen.
local entropyCounter = 0
local pool = ""
function M.randomHex(byteCount)
  byteCount = byteCount or 16
  local acc = M.beschleuniger()
  if acc and acc.randomBytes then
    local ok, b = pcall(acc.randomBytes, byteCount)
    if ok and type(b) == "string" and #b == byteCount then
      pool = M.sha256(pool .. b, 0)
      return hexVonBytes(b)
    end
  end
  local out = {}
  while #table.concat(out) < byteCount * 2 do
    entropyCounter = entropyCounter + 1
    local seed = table.concat({
      pool,
      tostring(os and os.epoch and os.epoch("utc") or 0),
      tostring(os and os.clock and os.clock() or 0),
      tostring(os and os.getComputerID and os.getComputerID() or 0),
      tostring(math.random(1, 2147483647)),
      tostring(math.random(1, 2147483647)),
      tostring(entropyCounter),
    }, ":")
    pool = M.sha256("pool:" .. seed, 0)
    out[#out + 1] = M.sha256("out:" .. seed, 0)
  end
  return table.concat(out):sub(1, byteCount * 2)
end

function M.istHex(s, laenge)
  return type(s) == "string" and (not laenge or #s == laenge) and s:match("^%x*$") ~= nil
end

-- Stream-XOR-Verschluesselung auf Basis von SHA-256-Keystream (z. B. Smartcard-Secret)
function M.xorCrypt(data, keyHex)
  local out = {}
  local idx = 0
  local pos = 1
  while pos <= #data do
    if idx > 0 and idx % 32 == 0 then M.yield() end
    local block = M.sha256Raw(keyHex .. ":" .. idx, 0)
    local chunk = data:sub(pos, pos + 31)
    local res = {}
    for i = 1, #chunk do
      res[i] = string.char(bxor(chunk:byte(i), block:byte(i)))
    end
    out[#out + 1] = table.concat(res)
    pos = pos + 32
    idx = idx + 1
  end
  return table.concat(out)
end

-- Base64 mit kooperativem Yielding
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local B64_REV = {}
for i = 1, #B64 do B64_REV[B64:byte(i)] = i - 1 end

function M.b64Encode(data)
  if not data or data == "" then return "" end
  local out = {}
  local n = #data
  local k = 0
  for i = 1, n, 3 do
    k = k + 1
    if k % 256 == 0 then M.yield() end
    local a, b, c = data:byte(i, i + 2)
    local b1 = a
    local b2 = b or 0
    local b3 = c or 0
    local v = bor(lshift(b1, 16), lshift(b2, 8), b3)
    local c1 = band(rshift(v, 18), 63) + 1
    local c2 = band(rshift(v, 12), 63) + 1
    local c3 = b and (band(rshift(v, 6), 63) + 1) or nil
    local c4 = c and (band(v, 63) + 1) or nil
    out[#out + 1] = B64:sub(c1, c1) .. B64:sub(c2, c2)
      .. (c3 and B64:sub(c3, c3) or "=")
      .. (c4 and B64:sub(c4, c4) or "=")
  end
  return table.concat(out)
end

function M.b64Decode(str)
  if not str or str == "" then return "" end
  str = str:gsub("%s+", "")
  local out = {}
  local k = 0
  for i = 1, #str, 4 do
    k = k + 1
    if k % 256 == 0 then M.yield() end
    local c1, c2, c3, c4 = str:byte(i, i + 3)
    local v1 = B64_REV[c1] or 0
    local v2 = B64_REV[c2] or 0
    local v3 = (c3 and c3 ~= 61) and B64_REV[c3] or nil
    local v4 = (c4 and c4 ~= 61) and B64_REV[c4] or nil
    local v = bor(lshift(v1, 18), lshift(v2, 12), lshift(v3 or 0, 6), v4 or 0)
    out[#out + 1] = string.char(band(rshift(v, 16), 255))
    if v3 then out[#out + 1] = string.char(band(rshift(v, 8), 255)) end
    if v4 then out[#out + 1] = string.char(band(v, 255)) end
  end
  return table.concat(out)
end

return M
