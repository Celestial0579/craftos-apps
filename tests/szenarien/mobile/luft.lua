-- Funkmedium ("Luft"): CraftOS-PC kennt keine Funkreichweite, jedes Modem
-- hoert alle anderen im selben Netz. Deshalb haengt hier jedes Funkmodem
-- an einem eigenen Netz, das nur dieser Computer hoert. Er reicht Frames
-- (Kanal 6500) nur an Modems in Reichweite weiter, wie CC: Tweaked:
-- 64 Bloecke, Endermodem ueberall (groessere Reichweite gilt fuer beide).
-- Dazu ein Modem am Kabel der Zentrale (Netz 0): hoert dort mit und speist
-- Frames ein, als kaemen sie von einem Geraet am Kabel.
--
-- Steuerkanal 6599 (vom Pocket); Antwort mit derselben id und nr (Zaehler
-- aller mitgeschnittenen Frames, als Marke fuer "seit"):
--   { pos = {x, y, z} }                  bewegt den Pocket
--   { ender = true }                     Pocket hat jetzt ein Endermodem
--   { kabel = frame }                    Frame am Kabel einspeisen
--   { frage = "gesehen", text = "..." }  Text in einem Frame in der Luft?
--   { frage = "zaehle", seit = nr, wo = "luft"|"kabel", quelle = "ap_a",
--     an = .., von = .., typ = .., mac = .., grund = .., proto = "tcp",
--     port = Zielport (TCP/UDP), op = .. (ARP) }
--                                        Anzahl passender Frames seit nr
--   { faelschen = true }                 Angreifer in der Luft: kippt in der
--                                        naechsten TLS-Antwort an den Pocket
--                                        ein Zeichen einer Unterschrift (sig)
--   { frage = "gefaelscht" }             wie oft das geschehen ist
local T = require("t")
local REICHWEITE = 64
local teilnehmer = {
  ap_a = { netz = 31, pos = { 0, 70, 0 } },       -- Zugangspunkt Zentrale
  ap_b = { netz = 32, pos = { 110, 70, 0 } },     -- Zugangspunkt Aussenposten
  ap_c = { netz = 34, pos = { -100, 70, 0 } },    -- Zugangspunkt Halle (Schluessel, Kabel der Zentrale)
  pocket = { netz = 33, pos = { 0, 70, 0 } },
}
for name, t in pairs(teilnehmer) do
  periphemu.create(name, "modem", t.netz)
  peripheral.call(name, "open", 6500)
end
peripheral.call("pocket", "open", 6599)
periphemu.create("kabel", "modem", 0)
peripheral.call("kabel", "open", 6500)

local function abstand(a, b)
  local dx, dy, dz = a[1] - b[1], a[2] - b[2], a[3] - b[3]
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function inReichweite(a, b)
  return a.ender or b.ender or abstand(a.pos, b.pos) <= REICHWEITE
end

local mitschnitt, nr = {}, 0
local FELDER = { "wo", "quelle", "an", "von", "typ", "mac", "grund", "proto", "port", "op" }

local function merke(wo, quelle, msg)
  nr = nr + 1
  if #mitschnitt >= 8000 then table.remove(mitschnitt, 1) end
  local m = type(msg) == "table" and msg or {}
  local d = type(m.daten) == "table" and m.daten or {}      -- IP-Paket oder ARP
  local s = type(d.daten) == "table" and d.daten or {}      -- TCP/UDP
  mitschnitt[#mitschnitt + 1] = {
    nr = nr, wo = wo, quelle = quelle, an = m.an, von = m.von, typ = m.typ, mac = m.mac, grund = m.grund,
    proto = d.proto, port = s.zport, op = d.op,
    text = wo == "luft" and textutils.serialize(msg) or nil,
  }
end

-- Angreifer in der Luft: einmal ein Hex-Zeichen hinter sig= kippen (TLS-
-- Antwort des Servers mit Zertifikat und Unterschrift)
local faelschen, gefaelscht = false, 0
local function faelsche(msg)
  local p = type(msg) == "table" and msg.typ == "ip" and type(msg.daten) == "table" and msg.daten
  local s = p and p.proto == "tcp" and type(p.daten) == "table" and p.daten
  local d = s and type(s.daten) == "string" and s.daten
  local i = d and select(3, d:find('sig%s*=%s*"()%x'))
  if not i then return end
  local c = d:sub(i, i)
  s.daten = d:sub(1, i - 1) .. (c == "0" and "1" or "0") .. d:sub(i + 1)
  faelschen = false
  gefaelscht = gefaelscht + 1
end

local function zaehle(f)
  local n = 0
  for _, m in ipairs(mitschnitt) do
    if m.nr > (tonumber(f.seit) or 0) then
      local passt = true
      for _, k in ipairs(FELDER) do
        if f[k] ~= nil and m[k] ~= f[k] then passt = false; break end
      end
      if passt then n = n + 1 end
    end
  end
  return n
end

while true do
  local _, seite, kanal, antwort, msg = os.pullEvent("modem_message")
  local von = teilnehmer[seite]
  if von and kanal == 6500 then
    if faelschen and seite ~= "pocket" then faelsche(msg) end
    merke("luft", seite, msg)
    for name, t in pairs(teilnehmer) do
      if name ~= seite and inReichweite(von, t) then
        peripheral.call(name, "transmit", kanal, antwort, msg)
      end
    end
  elseif seite == "kabel" and kanal == 6500 then
    merke("kabel", "kabel", msg)
  elseif seite == "pocket" and kanal == 6599 and type(msg) == "table" then
    if type(msg.pos) == "table" then teilnehmer.pocket.pos = msg.pos end
    if msg.ender ~= nil then teilnehmer.pocket.ender = msg.ender == true end
    if type(msg.kabel) == "table" then peripheral.call("kabel", "transmit", 6500, 6500, msg.kabel) end
    if msg.faelschen ~= nil then faelschen = msg.faelschen == true end
    local r = { id = msg.id, ok = true, nr = nr }
    if msg.frage == "gesehen" and type(msg.text) == "string" then
      r.gesehen = false
      for _, m in ipairs(mitschnitt) do
        if m.text and m.text:find(msg.text, 1, true) then r.gesehen = true; break end
      end
    elseif msg.frage == "zaehle" then
      r.anzahl = zaehle(msg)
    elseif msg.frage == "gefaelscht" then
      r.gefaelscht = gefaelscht
    end
    peripheral.call("pocket", "transmit", 6599, 6599, r)
  end
end
