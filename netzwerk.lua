-- netzwerk.lua - Netzwerk einrichten und pruefen (fuer ipstack.lua)
--
--   netzwerk einrichten          - Adresse fuer diesen Computer festlegen
--   netzwerk einrichten router   - Router mit mehreren Modems einrichten
--   netzwerk status              - Adressen, Weg, ARP-Tabelle
--   netzwerk ping <ziel> [n]     - Erreichbarkeit pruefen (IP oder Name)
--   netzwerk trace <ziel>        - Weg durchs Netz verfolgen
--   netzwerk dns <name>          - Namen aufloesen

local ip = require("ipstack")
local args = { ... }

local function frage(text, vorgabe)
  write(text .. (vorgabe and (" [" .. vorgabe .. "]") or "") .. ": ")
  local s = read()
  if s == "" then return vorgabe end
  return s
end

local function gueltig(t) return t and ip.ipZahl(t) ~= nil end

local function einrichten(alsRouter)
  local cfg = { schnittstellen = {}, routen = {} }
  if alsRouter then
    print("Router: jede Schnittstelle (Modem) bekommt eine Adresse in ihrem Netz.")
    for _, n in ipairs(peripheral.getNames()) do
      if peripheral.hasType(n, "modem") then
        local art = peripheral.call(n, "isWireless") and "Funk/Ender" or "Kabel"
        local a = frage("Modem '" .. n .. "' (" .. art .. ") - IP (leer = nicht benutzen)")
        if a then
          if not gueltig(a) then printError("Ungueltige IP."); return end
          local m = frage("  Maske", "255.255.255.0")
          cfg.schnittstellen[#cfg.schnittstellen + 1] = { modem = n, ip = a, maske = m }
        end
      end
    end
    if #cfg.schnittstellen == 0 then printError("Keine Schnittstelle gewaehlt."); return end
    cfg.weiterleiten = true
    cfg.gateway = frage("Standard-Gateway (leer = keins)")
    cfg.dns = frage("DNS-Server (leer = keiner)")
    print("Statische Routen (leer = fertig):")
    while true do
      local netz = frage("  Zielnetz, z. B. 10.2.0.0")
      if not netz then break end
      local maske = frage("  Maske", "255.255.255.0")
      local via = frage("  ueber Router-IP")
      if gueltig(netz) and gueltig(via) then
        cfg.routen[#cfg.routen + 1] = { netz = netz, maske = maske, via = via }
      else
        printError("  Ungueltig, uebersprungen.")
      end
    end
  else
    local dhcp = frage("Adresse per DHCP holen? (j/n)", "j")
    if dhcp:lower():sub(1, 1) == "j" then
      cfg.dhcp = true
      cfg.schnittstellen[1] = { modem = "auto" }
    else
      local a = frage("IP-Adresse, z. B. 10.0.0.10")
      if not gueltig(a) then printError("Ungueltige IP."); return end
      cfg.schnittstellen[1] = { modem = "auto", ip = a, maske = frage("Maske", "255.255.255.0") }
      cfg.gateway = frage("Gateway (leer = keins)")
      cfg.dns = frage("DNS-Server (leer = keiner)")
    end
  end
  ip.speichereKonfig(cfg)
  print("Gespeichert in " .. ip.KONFIG)
end

local function status()
  ip.starte(function()
    print("MAC (Computer-ID): " .. ip.mac)
    for _, i in ipairs(ip.ifs) do
      print(i.name .. ": " .. (i.ip and (ip.ipText(i.ip) .. " / " .. ip.ipText(i.maske)) or "keine Adresse"))
    end
    print("Gateway: " .. tostring(ip.cfg.gateway or "-") .. "   DNS: " .. tostring(ip.cfg.dns or "-"))
    print("Weiterleiten: " .. (ip.cfg.weiterleiten and "ja (Router)" or "nein"))
    for _, r in ipairs(ip.cfg.routen) do
      print("Route: " .. r.netz .. "/" .. r.maske .. " ueber " .. r.via)
    end
  end)
end

local function ping(ziel, anzahl)
  ip.starte(function()
    local ok = 0
    for n = 1, anzahl do
      local typ, von, ms = ip.ping(ziel, 2)
      if typ == "echo_antwort" then
        print("Antwort von " .. von .. ": " .. ms .. " ms")
        ok = ok + 1
      elseif typ then
        print(von .. ": " .. typ)
      else
        print("Keine Antwort (" .. tostring(von) .. ")")
      end
      if n < anzahl then sleep(1) end
    end
    print(ok .. " von " .. anzahl .. " Antworten.")
  end)
end

local function trace(ziel)
  ip.starte(function()
    for ttl = 1, 16 do
      local typ, von, ms = ip.ping(ziel, 2, ttl)
      if typ then
        print(ttl .. "  " .. von .. "  " .. ms .. " ms" .. (typ == "unerreichbar" and "  (unerreichbar)" or ""))
        if typ == "echo_antwort" or typ == "unerreichbar" then return end
      else
        print(ttl .. "  *")
      end
    end
  end)
end

local function dns(name)
  ip.starte(function()
    local a, fehler = ip.aufloesen(name)
    if a then print(name .. " -> " .. a) else printError(fehler) end
  end)
end

local befehl = args[1]
if befehl == "einrichten" then einrichten(args[2] == "router")
elseif befehl == "status" then status()
elseif befehl == "ping" and args[2] then ping(args[2], tonumber(args[3]) or 4)
elseif befehl == "trace" and args[2] then trace(args[2])
elseif befehl == "dns" and args[2] then dns(args[2])
else
  print("netzwerk einrichten [router]")
  print("netzwerk status")
  print("netzwerk ping <ziel> [anzahl]")
  print("netzwerk trace <ziel>")
  print("netzwerk dns <name>")
end
