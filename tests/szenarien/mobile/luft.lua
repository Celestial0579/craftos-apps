-- Funkmedium ("Luft"): CraftOS-PC kennt keine Funkreichweite, jedes Modem
-- hoert alle anderen im selben Netz. Deshalb haengt hier jedes Funkmodem
-- an einem eigenen Netz, das nur dieser Computer hoert. Er reicht Frames
-- (Kanal 6500) nur an Modems in Reichweite weiter, wie CC: Tweaked:
-- 64 Bloecke, Endermodem ueberall (groessere Reichweite gilt fuer beide).
--
-- Steuerkanal 6599 (vom Pocket): { pos = {x, y, z} } bewegt ihn,
-- { ender = true } meldet ein Endermodem, { frage = "gesehen", text = "..." }
-- prueft den Mitschnitt aller Frames in der Luft. Antwort mit derselben id.
local T = require("t")
local REICHWEITE = 64
local teilnehmer = {
  ap_a = { netz = 31, pos = { 0, 70, 0 } },       -- Zugangspunkt Zentrale
  ap_b = { netz = 32, pos = { 110, 70, 0 } },     -- Zugangspunkt Aussenposten
  pocket = { netz = 33, pos = { 0, 70, 0 } },
}
for name, t in pairs(teilnehmer) do
  periphemu.create(name, "modem", t.netz)
  peripheral.call(name, "open", 6500)
end
peripheral.call("pocket", "open", 6599)

local function abstand(a, b)
  local dx, dy, dz = a[1] - b[1], a[2] - b[2], a[3] - b[3]
  return math.sqrt(dx * dx + dy * dy + dz * dz)
end

local function inReichweite(a, b)
  return a.ender or b.ender or abstand(a.pos, b.pos) <= REICHWEITE
end

local mitschnitt = {}
while true do
  local _, seite, kanal, antwort, msg = os.pullEvent("modem_message")
  local von = teilnehmer[seite]
  if von and kanal == 6500 then
    if #mitschnitt >= 6000 then table.remove(mitschnitt, 1) end
    mitschnitt[#mitschnitt + 1] = textutils.serialize(msg)
    for name, t in pairs(teilnehmer) do
      if name ~= seite and inReichweite(von, t) then
        peripheral.call(name, "transmit", kanal, antwort, msg)
      end
    end
  elseif seite == "pocket" and kanal == 6599 and type(msg) == "table" then
    if type(msg.pos) == "table" then teilnehmer.pocket.pos = msg.pos end
    if msg.ender ~= nil then teilnehmer.pocket.ender = msg.ender == true end
    local r = { id = msg.id, ok = true, frames = #mitschnitt }
    if msg.frage == "gesehen" and type(msg.text) == "string" then
      r.gesehen = false
      for _, m in ipairs(mitschnitt) do
        if m:find(msg.text, 1, true) then r.gesehen = true; break end
      end
    end
    peripheral.call("pocket", "transmit", 6599, 6599, r)
  end
end
