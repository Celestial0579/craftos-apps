-- Radio-Empfaenger 10.0.0.21 / 10.0.0.22 (Szenario "radio"): startet das
-- echte Programm "radio empfaenger" mit Lautsprecher-Attrappen (Computer 1:
-- zwei Lautsprecher, Computer 2: einer), protokolliert jede Wiedergabe und
-- legt das Protokoll fuer den Test-Client auf Diskette 1 (/disk/empf<ID>.txt).
local T = require("t")
local mock = require("mock_radio")
local id = os.getComputerID()

periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0." .. (20 + id))
T.datei("/etc/radio.cfg", { rolle = "empfaenger", kanal = 1, lautstaerke = 1 })

local namen = (id == 1) and { "lautsprecher_a", "lautsprecher_b" } or { "lautsprecher_c" }
local attrappen = {}
for _, n in ipairs(namen) do attrappen[n] = mock.lautsprecher(n) end

local fehler = {}
local altPrintError = printError
_G.printError = function(...)
  local t = {}
  for i = 1, select("#", ...) do t[#t + 1] = tostring((select(i, ...))) end
  fehler[#fehler + 1] = table.concat(t, " ")
  return altPrintError(...)
end

local verlauf, bloecke, durchsagen, enden, titel = {}, {}, {}, {}, {}
local e

local function bericht()
  local b = { id = id, fehler = fehler, durchsagen = durchsagen, enden = enden, titel = titel,
              bloecke = bloecke, lautsprecher = {}, offen = 0 }
  if e then
    b.statistik = e.statistik
    b.letzterFehler = e.letzterFehler
    b.zustand = e:zustand()
    local i = e.info
    if i then
      b.info = { name = i.name, titel = i.titel, kuenstler = i.kuenstler, album = i.album,
                 lst = i.lst, status = i.status, verbunden = i.verbunden }
    end
  end
  -- Wiedergabe-Verlauf des Empfaengers (welcher Block) mit dem Protokoll der
  -- Attrappe (wann gestartet) zusammenfuehren: n-ter angenommener Block = Nr. n
  local proLs = {}
  for _, v in ipairs(verlauf) do
    proLs[v.ls] = proLs[v.ls] or {}
    table.insert(proLs[v.ls], v)
  end
  for name, st in pairs(attrappen) do
    local vl = proLs[name] or {}
    local liste = {}
    for _, p in ipairs(st.protokoll) do
      local v = vl[p.nr]
      if v then
        -- %.0f: %d kann in CraftOS-PC nur 32 Bit (Epoch-Millisekunden sind groesser)
        liste[#liste + 1] = string.format("%.0f;%.0f;%.0f;%.3f;%.0f;%.0f", v.lauf, v.seq,
          p.start, p.vol, p.pruef, p.spitze)
      else
        fehler[#fehler + 1] = "Wiedergabe ohne Verlaufseintrag: " .. name .. " Nr. " .. p.nr
      end
    end
    b.offen = b.offen + (#vl - #st.protokoll)
    b.lautsprecher[name] = liste
  end
  return b
end

local function echt(v) return type(v) == "number" and v == v and math.abs(v) < 1e15 end

local function beobachten()
  mock.warte(function() e = _G.__radio_empfaenger; return e ~= nil end, 60)
  if not e then
    fehler[#fehler + 1] = "radio empfaenger nicht gestartet"
  else
    e.verlauf = verlauf
    local orig = e.paket
    e.paket = function(self, m)
      if type(m) == "table" and m.radio == 1 and m.k == 1 then
        -- nur echte Bloecke protokollieren (der Client schickt auch kaputte Pakete)
        if m.typ == "block" and type(m.daten) == "string" and #m.daten == 3000 and echt(m.lauf)
          and echt(m.seq) and m.seq % 1 == 0 and echt(m.zeit) then
          bloecke[#bloecke + 1] = string.format("%.0f;%.0f;%.0f;%.3f;%.0f", m.lauf, m.seq, m.zeit,
            tonumber(m.lst) or -1, mock.hash(m.daten))
        elseif m.typ == "durchsage" and type(m.text) == "string" and echt(m.zeit) and echt(m.dauer) then
          durchsagen[#durchsagen + 1] = { text = m.text, zeit = m.zeit, dauer = m.dauer }
        elseif m.typ == "ende" and echt(m.lauf) and echt(m.seq) then
          enden[#enden + 1] = { lauf = m.lauf, seq = m.seq }
        elseif m.typ == "info" and type(m.titel) == "string" and titel[#titel] ~= m.titel then
          titel[#titel + 1] = m.titel
        end
      end
      return orig(self, m)
    end
  end
  mock.schreibe("/disk/bereit" .. id, "ja")
  mock.warteAufDatei("/disk/stopp", 300)
end

parallel.waitForAny(function()
  shell.run("/Apps/radio.lua", "empfaenger")
  fehler[#fehler + 1] = "radio empfaenger hat sich beendet"
  while true do os.pullEvent() end
end, mock.takt, function()
  local ok, err = pcall(beobachten)
  if not ok then fehler[#fehler + 1] = "Testskript: " .. tostring(err) end
end)
local ok, b = pcall(bericht)
if not ok then b = { id = id, fehler = { "Bericht: " .. tostring(b) } } end
mock.schreibe("/disk/empf" .. id .. ".txt", b)
