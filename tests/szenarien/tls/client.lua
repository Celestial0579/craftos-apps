-- TLS-Testclient 10.0.0.100, zugleich Lauscher: liest alle Frames im Netz mit
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")

local ip = require("ipstack")
local tls = require("tls")
local GEHEIM = "token-0123456789abcdef-GEHEIM"

-- Mitschnitt: zweites Modem im selben Netz, sieht jedes Frame
periphemu.create("right", "modem")
local spion = peripheral.wrap("right")
spion.open(6500)
local mitschnitt = {}

ip.starte(function()
  ip.prozess(function()
    while true do
      local _, seite, _, _, msg = os.pullEvent("modem_message")
      if seite == "right" then mitschnitt[#mitschnitt + 1] = textutils.serialize(msg) end
    end
  end, "spion")

  T.lauf(function()
    T.warteBis(function() return fs.exists("/disk/tls_ca.pub") end, 60)
    sleep(2)
    T.check("Ohne CA-Datei: verbinde lehnt ab", tls.verbinde(ip, "10.0.0.10", 443, 5) == nil)
    fs.makeDir("/etc")
    fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")

    local t0 = os.clock()
    local s, err = tls.verbinde(ip, "10.0.0.10", 443, 15)
    T.check("Handshake mit echtem Server", s ~= nil, err or string.format("%.1f s", os.clock() - t0))
    if s then
      s:senden(GEHEIM .. "\n")
      local a = s:zeile(15)
      T.check("Verschluesselte Antwort korrekt", a == "echo:" .. GEHEIM, a)
      local lang = string.rep("x", 3000)
      s:senden(lang .. "\n")
      T.check("Lange Nachricht (mehrere Datensaetze)", s:zeile(20) == "echo:" .. lang)
      s:schliessen()
    end
    sleep(1)
    local gesehen = false
    for _, m in ipairs(mitschnitt) do if m:find(GEHEIM, 1, true) then gesehen = true end end
    T.check("Mitschnitt enthaelt keinen Klartext", #mitschnitt > 0 and not gesehen, #mitschnitt .. " Frames")

    -- Gegenprobe Klartext: dort ist das Geheimnis sichtbar
    mitschnitt = {}
    local k = ip.tcpVerbinde("10.0.0.10", 80, 8)
    k:senden(GEHEIM .. "\n"); k:zeile(10); k:schliessen()
    sleep(1)
    gesehen = false
    for _, m in ipairs(mitschnitt) do if m:find(GEHEIM, 1, true) then gesehen = true end end
    T.check("Gegenprobe: ohne TLS ist es lesbar", gesehen)

    local f, ferr = tls.verbinde(ip, "10.0.0.10", 444, 15)
    T.check("Fremde CA wird abgelehnt", f == nil and tostring(ferr):find("CA") ~= nil, ferr)
    local h, herr = tls.verbinde(ip, "10.0.0.10", 443, 15, "anderer.test")
    T.check("Falscher Hostname wird abgelehnt", h == nil, herr)

    -- Manipulation unterwegs: ein Zeichen im verschluesselten Strom kippen.
    -- Dazu den TCP-Socket abfangen, den tls.verbinde benutzt.
    local orig = ip.tcpVerbinde
    local kippen = false
    ip.tcpVerbinde = function(...)
      local s0, e0 = orig(...)
      if not s0 then return s0, e0 end
      local emp = s0.empfangen
      function s0:empfangen(t)
        local d = emp(self, t)
        if d and kippen and #d > 40 then
          kippen = false
          local i = 20
          local c = d:sub(i, i) == "a" and "b" or "a"
          d = d:sub(1, i - 1) .. c .. d:sub(i + 1)
        end
        return d
      end
      return s0
    end
    local m = tls.verbinde(ip, "10.0.0.10", 443, 15)
    ip.tcpVerbinde = orig
    if m then
      kippen = true
      m:senden("hallo\n")
      local a = m:zeile(10)
      T.check("Manipulierter Datensatz wird verworfen", a == nil and not m:offen(), a)
      m:schliessen()
    else
      T.check("Manipulierter Datensatz wird verworfen", false, "kein Handshake")
    end

    -- ent_proto nutzt TLS automatisch, sobald /etc/tls_ca.pub da ist
    local proto = require("ent_proto")
    local p = proto.verbinde(ip, "10.0.0.10", 443, 15)
    T.check("ent_proto.verbinde nutzt TLS", p ~= nil and p.verschluesselt ~= nil)
    if p then p:schliessen() end
  end)
end)
