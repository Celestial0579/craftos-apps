-- tests/lib/netzhilfe.lua - Hilfen fuer die Szenarien tlsdienste und gitspiegel
--
--   local H = require("netzhilfe")
--   H.warte(fn, sekunden)        wartet per Uhr (fn darf selbst Ereignisse holen)
--   H.spion(seite)               zweites Modem, das jeden Frame im Netz mitliest
--   H.fenster()                  unsichtbares Fenster fuer Programme mit Oberflaeche
--   H.zeile(fenster, y)          Text einer Fensterzeile
--   H.ms(fn)                     Laufzeit von fn in Millisekunden (+ Ergebnisse)

local H = {}

function H.warte(bedingung, sekunden)
  local ende = os.clock() + (sekunden or 10)
  while true do
    local r = bedingung()
    if r then return r end
    if os.clock() >= ende then return false end
    sleep(0.2)
  end
end

function H.ms(fn, ...)
  local t0 = os.epoch("utc")
  local erg = table.pack(fn(...))
  return os.epoch("utc") - t0, table.unpack(erg, 1, erg.n)
end

local function ipZahl(t)
  local a, b, c, d = tostring(t):match("^(%d+)%.(%d+)%.(%d+)%.(%d+)$")
  if not a then return nil end
  return ((tonumber(a) * 256 + tonumber(b)) * 256 + tonumber(c)) * 256 + tonumber(d)
end

-- Spion: liest alle Frames auf Kanal 6500 mit. :lauf() als eigene Coroutine
-- starten (parallel.waitForAny). Sucht Klartext-Marken und merkt sich, welche
-- TCP-Ports zwischen welchen Rechnern benutzt wurden.
function H.spion(seite)
  periphemu.create(seite, "modem")
  local m = peripheral.wrap(seite)
  m.open(6500)
  local sp = { frames = 0, marken = {}, gefunden = {}, ports = {} }
  function sp:suche(marke) self.marken[#self.marken + 1] = marke end
  function sp:gesehen(marke) return self.gefunden[marke] == true end
  -- wurde TCP von a nach b auf Port p gesehen?
  function sp:tcp(a, b, p)
    return self.ports[tostring(ipZahl(a)) .. ">" .. tostring(ipZahl(b)) .. ":" .. tostring(p)] == true
  end
  function sp:lauf()
    while true do
      local _, s, _, _, msg = os.pullEvent("modem_message")
      if s == seite and type(msg) == "table" and msg.cceth then
        self.frames = self.frames + 1
        local p = msg.daten
        if type(p) == "table" and p.proto == "tcp" and type(p.daten) == "table" then
          self.ports[tostring(p.quelle) .. ">" .. tostring(p.ziel) .. ":" .. tostring(p.daten.zport)] = true
        end
        if #self.marken > 0 then
          local ok, t = pcall(textutils.serialize, msg)
          for _, mk in ipairs(self.marken) do
            if ok and t:find(mk, 1, true) then self.gefunden[mk] = true end
          end
        end
      end
    end
  end
  return sp
end

function H.fenster(breite, hoehe)
  return window.create(term.current(), 1, 1, breite or 51, hoehe or 19, false)
end

function H.zeile(w, y)
  return ((w.getLine(y or 1)) or ""):gsub("%s+$", "")
end

return H
