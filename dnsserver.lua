-- dnsserver.lua - Namensdienst (UDP-Port 53)
--
--   dnsserver [weiter-ip]
--     weiter-ip = uebergeordneter DNS-Server, den er fragt, wenn er einen
--                 Namen selbst nicht kennt (fuer ein "Internet" aus vielen Netzen)
--
-- Server (Webserver, Mailserver) tragen sich selbst ein. Feste Eintraege:
-- /etc/dns_fest, je Zeile "name ip", z. B. "shop.mc 10.0.0.20".
-- Ein Name gehoert dem, der ihn zuerst eintraegt (nach IP).

local ip = require("ipstack")
local args = { ... }

local EINTRAEGE, FEST, EINST = "/etc/dns_eintraege", "/etc/dns_fest", "/etc/dns.cfg"

local function lade(datei)
  if not fs.exists(datei) then return nil end
  local f = fs.open(datei, "r"); local t = textutils.unserialize(f.readAll() or ""); f.close()
  return t
end

local function speichere(datei, t)
  if not fs.exists("/etc") then fs.makeDir("/etc") end
  local f = fs.open(datei, "w"); f.write(textutils.serialize(t)); f.close()
end

local weiter = args[1]
if weiter then speichere(EINST, { weiter = weiter }) else weiter = (lade(EINST) or {}).weiter end

local eintraege = lade(EINTRAEGE) or {}     -- name -> ip

local function festeEintraege()
  local t = {}
  if fs.exists(FEST) then
    local f = fs.open(FEST, "r")
    while true do
      local l = f.readLine()
      if not l then break end
      local n, a = l:match("^%s*(%S+)%s+(%d+%.%d+%.%d+%.%d+)")
      if n then t[n:lower()] = a end
    end
    f.close()
  end
  return t
end

local function gueltigerName(n)
  return type(n) == "string" and #n <= 64 and n:match("^[%w%-%.]+$") ~= nil
end

ip.starte(function()
  local sock = ip.udp(53)
  print("DNS-Server auf " .. tostring(ip.meineIp()) .. (weiter and (", fragt weiter bei " .. weiter) or "")
    .. " (Strg+T beendet)")

  -- Anfragen an den uebergeordneten Server laufen nebenher
  local function weiterfragen(name, an, port)
    ip.prozess(function()
      local s = ip.udp()
      s:senden(weiter, 53, { typ = "frage", name = name })
      local d = s:empfangen(2)
      s:schliessen()
      local antwortIp = type(d) == "table" and d.typ == "antwort" and d.ip or nil
      sock:senden(an, port, { typ = "antwort", name = name, ip = antwortIp })
    end, "dns-weiter")
  end

  while true do
    local d, von, port = sock:empfangen()
    if type(d) == "table" and gueltigerName(d.name) then
      local name = d.name:lower()
      if d.typ == "frage" then
        local a = festeEintraege()[name] or eintraege[name]
        if a or not weiter then
          sock:senden(von, port, { typ = "antwort", name = name, ip = a })
        else
          weiterfragen(name, von, port)
        end
      elseif d.typ == "eintragen" then
        local fest = festeEintraege()[name]
        local alt = eintraege[name]
        if fest then
          sock:senden(von, port, { typ = "eingetragen", ok = (fest == von), fehler = "Fester Eintrag" })
        elseif alt and alt ~= von then
          sock:senden(von, port, { typ = "eingetragen", ok = false, fehler = "Name gehoert " .. alt })
        else
          eintraege[name] = von              -- immer die Absender-IP, nie eine fremde
          speichere(EINTRAEGE, eintraege)
          sock:senden(von, port, { typ = "eingetragen", ok = true })
          if alt ~= von then print(os.date("%H:%M") .. "  " .. name .. " -> " .. von) end
        end
      end
    end
  end
end)
