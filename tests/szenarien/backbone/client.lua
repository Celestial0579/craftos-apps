-- Client in Basis 1 (10.1.0.100): erreicht Dienste in Basis 0 ueber 2 Cores
local T = require("t")
periphemu.create("top", "modem", 11)
T.datei("/etc/netz.cfg", {
  schnittstellen = { { modem = "top", ip = "10.1.0.100", maske = "255.255.255.0" } },
  gateway = "10.1.0.1", dns = "10.0.0.53", routen = {},
})

local ip = require("ipstack")

ip.starte(function()
  T.lauf(function()
    T.check("Eigener Router erreichbar", ip.ping("10.1.0.1", 3) == "echo_antwort")

    -- Routing-Konvergenz abwarten (Hello 10 s, Sitzungen, Updates)
    local bis = os.clock() + 120
    local ok
    repeat
      ok = ip.ping("10.0.0.53", 2) == "echo_antwort"
      if not ok then sleep(2) end
    until ok or os.clock() > bis
    T.check("Root-DNS in Basis 0 ueber den Backbone erreichbar", ok, string.format("nach %.0f s", os.clock()))

    -- Duplikate zaehlen: 10 Pings, wie viele Echo-Antworten kommen an?
    local antworten, gesendet = 0, 0
    for _ = 1, 10 do
      local id = math.random(1, 1e9)
      ip.sendeIp("10.0.0.53", "icmp", { typ = "echo", id = id })
      gesendet = gesendet + 1
      local t = os.startTimer(1.5)
      while true do
        local e, a = os.pullEvent()
        if e == "ip_icmp" and a.id == id then antworten = antworten + 1
        elseif e == "timer" and a == t then break end
      end
    end
    T.check("Keine doppelten Pakete im Ender-Netz", antworten == gesendet,
      antworten .. " Antworten auf " .. gesendet .. " Pings")

    local wert = ip.aufloesen("web.mc")
    T.check("DNS: web.mc aufloesen", wert == "10.0.0.80", wert)

    local s, err = ip.tcpVerbinde("web.mc", 80, 10)
    T.check("TCP: Verbindung zum Webserver", s ~= nil, err)
    if s then
      s:senden("GET / CTTP/1.0\nHost: web.mc\nLaenge: 0\n\n")
      local erste = s:zeile(10)
      T.check("CTTP: Seite geladen", erste and erste:match("^CTTP/%S+%s+200") ~= nil, erste)
      s:schliessen()
    end

    -- Firewall von Basis 0: nur DNS und Web freigegeben, Ping erlaubt
    local s2 = ip.tcpVerbinde("10.0.0.53", 80, 4)
    T.check("Firewall: nicht freigegebener Port in Basis 0 gesperrt", s2 == nil)
    if s2 then s2:schliessen() end

    -- Ausfall: Core 2 schaltet sich bei ~75 s ab. Nach Haltezeit (35 s)
    -- muss der Weg ueber die Zweitanbindung an Core 1 laufen.
    while os.clock() < 80 do sleep(1) end
    local ende = os.clock() + 90
    local wieder
    repeat
      wieder = ip.ping("10.0.0.53", 2) == "echo_antwort"
      if not wieder then sleep(2) end
    until (wieder and os.clock() > 85) or os.clock() > ende
    T.check("Ausfall Core 2: Weg ueber Zweitanbindung", wieder, string.format("bei %.0f s", os.clock()))
    local typ, _, _ = ip.ping("10.0.0.80", 3)
    T.check("Ausfall Core 2: Webserver weiter erreichbar", typ == "echo_antwort")
  end)
end)
