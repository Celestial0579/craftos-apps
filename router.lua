-- router.lua - leitet IP-Pakete zwischen mehreren Netzen weiter
-- Vorher einrichten: "netzassistent" (Rolle Router) oder "netzwerk einrichten router".
-- Beispiel: Kabelmodem fuer das Basis-Netz 10.1.0.0/24, Ender-Modem fuer das
-- Backbone 100.64.0.0/24. Beenden mit Strg+T.
--
-- Mit Abschnitt "bgp" in /etc/netz.cfg lernt der Router die Wege zu den
-- anderen Basen selbst (bgp.lua). Mit /etc/firewall.cfg filtert er Pakete.
-- Mit Abschnitt "nat" in /etc/netz.cfg uebersetzt er Adressen (nat.lua):
-- die inneren Netze erscheinen draussen unter seiner aeusseren Adresse.

local ip = require("ipstack")

ip.starte(function()
  if not ip.cfg.weiterleiten then
    printError("Dieser Computer ist nicht als Router eingerichtet.")
    print("Erst: netzassistent (Rolle Router)")
    return
  end
  local bgp
  if ip.cfg.bgp then
    bgp = require("bgp")
    bgp.starte(ip, ip.cfg.bgp)
  end

  local function zeile(y, t)
    local w = term.getSize()
    term.setCursorPos(1, y)
    term.clearLine()
    term.write(t:sub(1, w))
  end

  while true do
    local _, h = term.getSize()
    term.clear()
    local y = 1
    zeile(y, "Router laeuft (Strg+T beendet)"); y = y + 1
    for _, i in ipairs(ip.ifs) do
      zeile(y, " " .. i.name .. ": " .. ip.ipText(i.ip) .. " / " .. ip.ipText(i.maske)); y = y + 1
    end
    local s = ip.statistik
    zeile(y, "Weiter: " .. s.weitergeleitet .. "  Verworfen: " .. s.verworfen
      .. "  Gesperrt: " .. s.gesperrt .. (ip.firewall and "" or "  (keine Firewall)")); y = y + 1
    if ip.firewall and #ip.firewall.fehler > 0 then
      zeile(y, "Firewall: Fehler in Zeile " .. table.concat(ip.firewall.fehler, ", ")); y = y + 1
    end
    local weiter = ip.firewall and ip.firewall.weiterleitungen or {}
    if ip.nat then
      zeile(y, "NAT aussen " .. ip.nat.aussen.name .. " " .. ip.ipText(ip.nat.aussen.ip) .. ": "
        .. ip.nat.anzahl .. " Verbindungen, " .. #weiter .. " Weiterleitungen"); y = y + 1
    elseif #weiter > 0 then
      zeile(y, "Portweiterleitung ohne NAT wirkungslos (netz.cfg: nat)"); y = y + 1
    end
    if bgp then
      zeile(y, "BGP AS " .. tostring(ip.cfg.bgp.as) .. " - Nachbarn:"); y = y + 1
      for a, n in pairs(bgp.nachbarn) do
        local wege = 0
        for _ in pairs(n.rein) do wege = wege + 1 end
        zeile(y, "  " .. a .. "  AS " .. tostring(n.as) .. "  " .. n.zustand .. "  " .. wege .. " Wege")
        y = y + 1
      end
      zeile(y, "Wege:"); y = y + 1
      for _, r in pairs(bgp.beste) do
        if y >= h - 2 then break end
        local pfad = #r.pfad > 0 and table.concat(r.pfad, " ") or "eigenes Netz"
        zeile(y, "  " .. r.netz .. "/" .. r.maske .. (r.via and (" ueber " .. r.via) or "") .. " [" .. pfad .. "]")
        y = y + 1
      end
      if bgp.protokoll[1] and y <= h then zeile(h, bgp.protokoll[1]) end
    end
    sleep(2)
  end
end)
