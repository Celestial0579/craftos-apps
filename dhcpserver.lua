-- dhcpserver.lua - vergibt IP-Adressen im eigenen Netz
--
--   dhcpserver <von-ip> <bis-ip> [gateway] [dns]
--   z. B. dhcpserver 10.0.0.100 10.0.0.199 10.0.0.1 10.0.0.2
--   dhcpserver            - mit der zuletzt benutzten Einstellung
--
-- Der Server selbst braucht eine feste Adresse ("netzwerk einrichten",
-- DHCP = n). Jeder Computer behaelt seine Adresse (nach Computer-ID).

local ip = require("ipstack")
local args = { ... }

local EINST, LEASES = "/etc/dhcp.cfg", "/etc/dhcp_leases"

local function lade(datei)
  if not fs.exists(datei) then return nil end
  local f = fs.open(datei, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  return t
end

local function speichere(datei, t)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(datei, "w"); f.write(textutils.serialize(t)); f.close()
end

local einst = lade(EINST)
if args[1] then
  einst = { von = args[1], bis = args[2], gateway = args[3], dns = args[4] }
  speichere(EINST, einst)
end
if not einst or not ip.ipZahl(einst.von) or not ip.ipZahl(einst.bis or "") then
  print("Aufruf: dhcpserver <von-ip> <bis-ip> [gateway] [dns]")
  return
end

local leases = lade(LEASES) or {}     -- mac -> ip

ip.starte(function()
  if ip.cfg.dhcp then
    printError("Der DHCP-Server braucht eine feste Adresse (netzwerk einrichten).")
    return
  end
  local iface = ip.ifs[1]
  local maske = ip.ipText(iface.maske)
  local sock = ip.udp(67)
  print("DHCP-Server: " .. einst.von .. " - " .. einst.bis .. " (Strg+T beendet)")

  local function vergeben(ipText)
    for _, v in pairs(leases) do if v == ipText then return true end end
    return ipText == ip.meineIp()
  end

  local function adresseFuer(mac)
    if leases[mac] then return leases[mac] end
    for n = ip.ipZahl(einst.von), ip.ipZahl(einst.bis) do
      local t = ip.ipText(n)
      if not vergeben(t) then return t end
    end
  end

  while true do
    local d = sock:empfangen()
    if type(d) == "table" and d.mac then
      local mac = tostring(d.mac)
      if d.typ == "suche" then
        local a = adresseFuer(mac)
        if a then
          sock:senden("255.255.255.255", 68, { typ = "angebot", mac = d.mac, ip = a })
        else
          printError("Keine Adressen mehr frei!")
        end
      elseif d.typ == "anfrage" and d.ip then
        local a = adresseFuer(mac)
        if a == d.ip then
          leases[mac] = a
          speichere(LEASES, leases)
          sock:senden("255.255.255.255", 68, { typ = "bestaetigt", mac = d.mac, ip = a,
            maske = maske, gateway = einst.gateway, dns = einst.dns })
          print(os.date("%H:%M") .. "  Computer " .. mac .. " -> " .. a)
        end
      end
    end
  end
end)
