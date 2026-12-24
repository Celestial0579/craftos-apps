-- NAT-Szenario: Test-Client in Basis A (10.0.0.100, Kabelnetz 21)
--
--            DNS 100.65.0.53
--                  |  (Netz 23)
--            Kern 100.65.0.1 / 100.64.0.1  (AS 64512)
--                  |  (Netz 20)
--        +---------+-----------+
--   Router A 100.64.0.2    Router B 100.64.0.3      beide mit NAT
--   innen 10.0.0.1         innen 10.0.0.1           gleicher Bereich!
--   |  (Netz 21)           |  (Netz 22)
--   a.mc 10.0.0.80         b.mc 10.0.0.80
--   Client 10.0.0.100
--   innerer Router 10.0.0.2 mit 10.9.0.0/24 (BGP nur nach innen)
local T = require("t")
periphemu.create("top", "modem", 21)
T.datei("/etc/netz.cfg", {
  schnittstellen = { { modem = "top", ip = "10.0.0.100", maske = "255.255.255.0" } },
  gateway = "10.0.0.1", dns = "100.65.0.53", routen = {},
})

local ip = require("ipstack")

local function seite(ziel, port, host)
  local s, err = ip.tcpVerbinde(ziel, port, 6)
  if not s then return nil, err end
  s:senden("GET / CTTP/1.0\nHost: " .. host .. "\nLaenge: 0\n\n")
  local z = s:zeile(6)
  s:schliessen()
  return z
end
local function ok200(z) return type(z) == "string" and z:match("^CTTP/%S+%s+200") ~= nil end

-- Frage an den Pruefdienst des Kerns (UDP 5999, geht durch NAT A)
local function frageKern(was, sekunden)
  local sock = ip.udp()
  sock:senden("100.64.0.1", 5999, was)
  local d = sock:empfangen(sekunden)
  sock:schliessen()
  return d
end

ip.starte(function()
  T.lauf(function()
    -- Server tragen sich ueber NAT beim DNS draussen ein: dort steht die
    -- aeussere Router-Adresse, nicht 10.0.0.80
    local b = T.warteBis(function() return ip.aufloesen("b.mc") end, 60)
    T.check("DNS hinter NAT: b.mc = aeussere Adresse von Router B", b == "100.64.0.3", b)
    local a = T.warteBis(function() return ip.aufloesen("a.mc") end, 30)
    T.check("DNS hinter NAT: a.mc = aeussere Adresse von Router A", a == "100.64.0.2", a)

    T.check("Ping nach draussen durch NAT", ip.ping("100.65.0.53", 3) == "echo_antwort")

    -- Basis A -> Basis B: Masquerading in A, Portweiterleitung in B, beide 10.0.0.0/24
    local z, err = seite("b.mc", 80, "b.mc")
    T.check("Webseite in Basis B mit gleichem Adressbereich", ok200(z), z or err)
    z, err = seite("100.64.0.3", 8080, "b.mc")
    T.check("Portweiterleitung mit anderem Port (8080 -> 80)", ok200(z), z or err)
    local s = ip.tcpVerbinde("100.64.0.3", 25, 3)
    T.check("Port ohne Weiterleitung bleibt zu", s == nil)
    if s then s:schliessen() end

    -- Hairpin: a.mc zeigt auf die aeussere Adresse des eigenen Routers
    z, err = seite("a.mc", 80, "a.mc")
    T.check("Hairpin: eigener Server ueber die aeussere Adresse", ok200(z), z or err)

    -- Traceroute durch NAT: ICMP "zeit" vom Kern kommt zurueckuebersetzt an
    local typ, von = ip.ping("100.65.0.53", 3, 1)
    T.check("Traceroute Hop 1: Router A", typ == "zeit" and von == "10.0.0.1", tostring(typ) .. " " .. tostring(von))
    typ, von = ip.ping("100.65.0.53", 3, 2)
    T.check("Traceroute Hop 2 durch NAT: Kern", typ == "zeit" and von == "100.64.0.1", tostring(typ) .. " " .. tostring(von))

    -- BGP: draussen sind nur die aeusseren Adressen bekannt, kein 10.0.0.0
    local wege
    local bis = os.clock() + 90
    repeat
      local d = frageKern("wege", 3)
      wege = type(d) == "table" and type(d.wege) == "table" and d.wege or {}
      local text = table.concat(wege, " ")
      local fertig = text:find("100.64.0.2/255.255.255.255", 1, true) and text:find("100.64.0.3/255.255.255.255", 1, true)
      if not fertig then sleep(2) end
    until fertig or os.clock() > bis
    local text = table.concat(wege, " ")
    T.check("BGP: Router A meldet nur seine aeussere Adresse (/32)",
      text:find("100.64.0.2/255.255.255.255", 1, true) ~= nil, text)
    T.check("BGP: Router B meldet nur seine aeussere Adresse (/32)",
      text:find("100.64.0.3/255.255.255.255", 1, true) ~= nil, text)
    T.check("BGP: inneres Netz 10.0.0.0 nicht gemeldet", not text:find("10.0.0.", 1, true), text)
    -- erst wenn Router A das Netz von innen kennt (Ping geht), zaehlt, dass
    -- der Kern es auch danach nicht lernt (BGP meldet Aenderungen sofort)
    T.check("Netz des inneren Routers aus Basis A erreichbar", T.warteBis(function()
      return ip.ping("10.9.0.1", 2) == "echo_antwort" end, 60))
    local innenGemeldet
    local ende = os.clock() + 10
    repeat
      local d = frageKern("wege", 3)
      local t = type(d) == "table" and type(d.wege) == "table" and table.concat(d.wege, " ") or ""
      if t:find("10.9.0.", 1, true) then innenGemeldet = t end
      if not innenGemeldet then sleep(1) end
    until innenGemeldet or os.clock() > ende
    T.check("BGP: von innen gelerntes Netz 10.9.0.0 nicht nach draussen", innenGemeldet == nil, innenGemeldet)

    -- Zugriffe von draussen (der Kern prueft und antwortet)
    local erg = frageKern("pruefe", 30)
    T.check("Pruefdienst des Kerns antwortet", type(erg) == "table")
    erg = type(erg) == "table" and erg or {}
    T.check("Von draussen direkt ins innere Netz: verborgen", erg.direktInnen == false, tostring(erg.direktInnen))
    T.check("Portweiterleitung von draussen trotz 'standard weiter sperren'", ok200(erg.weiterA), erg.weiterA)
    T.check("Ausdrueckliche Sperre schlaegt Portweiterleitung", erg.gesperrtB == nil, erg.gesperrtB)

    -- nach allem: Basis B weiter erreichbar (Eintraege und Ports sauber)
    z, err = seite("b.mc", 80, "b.mc")
    T.check("Zweiter Abruf Basis B", ok200(z), z or err)
  end)
end)
