-- NAT-Szenario: Kern-Router draussen (AS 64512)
--   top    100.64.0.1/24  Kabelnetz 20 (Router A .2, Router B .3)
--   bottom 100.65.0.1/24  Kabelnetz 23 (DNS)
-- Statische Route 10.0.0.0/24 ueber Router B: damit prueft der Kern, dass
-- ein NAT-Router das innere Netz trotzdem nicht direkt von draussen erreichbar
-- macht. Pruefdienst auf UDP 5999 fuer den Test-Client:
--   "wege"    -> gelernte BGP-Wege (ohne eigene Netze)
--   "pruefe"  -> Zugriffe von draussen (direkt innen, Weiterleitung, Sperre)
local T = require("t")
periphemu.create("top", "modem", 20)
periphemu.create("bottom", "modem", 23)
T.datei("/etc/netz.cfg", {
  schnittstellen = {
    { modem = "top", ip = "100.64.0.1", maske = "255.255.255.0" },
    { modem = "bottom", ip = "100.65.0.1", maske = "255.255.255.0" },
  },
  routen = { { netz = "10.0.0.0", maske = "255.255.255.0", via = "100.64.0.3" } },
  weiterleiten = true, dns = "100.65.0.53",
  bgp = { as = 64512, auto = true },
})

local ip = require("ipstack")
local bgp = require("bgp")

local function seite(ziel, host)
  local s = ip.tcpVerbinde(ziel, 80, 6)
  if not s then return nil end
  s:senden("GET / CTTP/1.0\nHost: " .. host .. "\nLaenge: 0\n\n")
  local z = s:zeile(6)
  s:schliessen()
  return z
end

ip.starte(function()
  bgp.starte(ip, ip.cfg.bgp)
  local sock = ip.udp(5999)
  while true do
    local d, von, port = sock:empfangen()
    if d == "wege" then
      local wege = {}
      for k, r in pairs(bgp.beste) do if not r.eigen then wege[#wege + 1] = k end end
      table.sort(wege)
      sock:senden(von, port, { wege = wege })
    elseif d == "pruefe" then
      ip.prozess(function()
        local erg = {}
        -- Ping, weil Router B TCP vom Kern ausdruecklich sperrt (die Firewall
        -- soll hier nicht statt NAT verbergen)
        erg.direktInnen = ip.ping("10.0.0.80", 3) == "echo_antwort"
        erg.weiterA = seite("100.64.0.2", "a.mc")
        erg.gesperrtB = seite("100.64.0.3", "b.mc")
        sock:senden(von, port, erg)
      end, "pruefe")
    end
  end
end)
