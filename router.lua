-- router.lua - leitet IP-Pakete zwischen mehreren Netzen weiter
-- Vorher einrichten: "netzwerk einrichten router" (jedes Modem = ein Netz).
-- Beispiel: Kabelmodem fuer das Haus-Netz 10.0.0.0/24, Ender-Modem fuer das
-- "Internet" 100.64.0.0/16. Beenden mit Strg+T.

local ip = require("ipstack")

ip.starte(function()
  if not ip.cfg.weiterleiten then
    printError("Dieser Computer ist nicht als Router eingerichtet.")
    print("Erst: netzwerk einrichten router")
    return
  end
  term.clear(); term.setCursorPos(1, 1)
  print("Router laeuft (Strg+T beendet).")
  for _, i in ipairs(ip.ifs) do
    print("  " .. i.name .. ": " .. ip.ipText(i.ip) .. " / " .. ip.ipText(i.maske))
  end
  if ip.cfg.gateway then print("  Standard-Gateway: " .. ip.cfg.gateway) end
  local _, y = term.getCursorPos()
  while true do
    local s = ip.statistik
    term.setCursorPos(1, y + 1)
    term.clearLine()
    write("Weitergeleitet: " .. s.weitergeleitet .. "  Verworfen: " .. s.verworfen
      .. "  Eigene: " .. s.empfangen)
    sleep(2)
  end
end)
