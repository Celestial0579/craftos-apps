-- dnsserver.lua - Namensdienst (UDP-Port 53)
--
--   dnsserver [weiter-ip]
--     weiter-ip = uebergeordneter DNS-Server, den er fragt, wenn er einen
--                 Namen selbst nicht kennt (fuer ein "Internet" aus vielen Netzen)
--
-- Unterstuetzte Record-Typen: A, CNAME, MX, SRV, TXT
-- Server tragen sich per ip.dnsEintragen(...) selbst ein.
-- Feste Eintraege in /etc/dns_fest, je Zeile:
--   shop.mc 10.0.0.20                      (A-Record, Kurzform)
--   dc.ad.local A 10.1.0.10
--   www.ad.local CNAME web.ad.local
--   ad.local MX 10 mail.ad.local
--   _ldap._tcp.ad.local SRV 10 10 389 dc.ad.local
--   ad.local TXT "v=spf1 mx ~all"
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

-- eintraege[name] = { owner = "ip", A = "ip", CNAME = "ziel", MX = {{pref, host}}, SRV = {{prio, weight, port, target}}, TXT = {...} }
local eintraege = lade(EINTRAEGE) or {}
for k, v in pairs(eintraege) do
  if type(v) == "string" then
    eintraege[k] = { owner = v, A = v }
  end
end

local function kopieListe(t)
  local r = {}
  for i, v in ipairs(t) do
    local c = {}
    for k, val in pairs(v) do c[k] = val end
    r[i] = c
  end
  return r
end

local function festeEintraege()
  local t = {}
  if not fs.exists(FEST) then return t end
  local function rec(name)
    name = name:lower()
    t[name] = t[name] or {}
    return t[name]
  end
  local f = fs.open(FEST, "r")
  while true do
    local l = f.readLine()
    if not l then break end
    l = l:gsub("#.*$", ""):match("^%s*(.-)%s*$")
    if l ~= "" then
      local n, a = l:match("^(%S+)%s+(%d+%.%d+%.%d+%.%d+)$")
      if n then
        rec(n).A = a
      else
        local name, rtype, rest = l:match("^(%S+)%s+(%a+)%s+(.+)$")
        if name and rtype then
          rtype = rtype:upper()
          local r = rec(name)
          if rtype == "A" and rest:match("^%d+%.%d+%.%d+%.%d+$") then
            r.A = rest
          elseif rtype == "CNAME" then
            r.CNAME = rest:match("^(%S+)"):lower()
          elseif rtype == "MX" then
            local pref, host = rest:match("^(%d+)%s+(%S+)")
            if pref and host then
              r.MX = r.MX or {}
              r.MX[#r.MX + 1] = { pref = tonumber(pref), host = host:lower() }
            end
          elseif rtype == "SRV" then
            local prio, weight, port, target = rest:match("^(%d+)%s+(%d+)%s+(%d+)%s+(%S+)")
            if prio and target then
              r.SRV = r.SRV or {}
              r.SRV[#r.SRV + 1] = {
                prio = tonumber(prio), weight = tonumber(weight),
                port = tonumber(port), target = target:lower()
              }
            end
          elseif rtype == "TXT" then
            local txt = rest:match('^"(.*)"$') or rest
            r.TXT = r.TXT or {}
            r.TXT[#r.TXT + 1] = txt
          end
        end
      end
    end
  end
  f.close()
  return t
end

local function gueltigerName(n)
  return type(n) == "string" and #n <= 64 and n:match("^[%w_%-%.]+$") ~= nil
end

-- Feste Eintraege gehen vor, aber nur fuer ihren eigenen Typ. A und CNAME
-- zaehlen dabei zusammen (beide bestimmen die Adresse des Namens). So
-- verdeckt z. B. ein fester A-Record nicht den eingetragenen MX derselben
-- Domain - eine Domain kann Webserver (A) und Mailserver (MX) zugleich sein.
local ADRESSE = { A = true, CNAME = true }

local function festFuer(fest, name, rtype)
  local f = fest[name]
  if not f then return nil end
  if ADRESSE[rtype] then
    if f.A ~= nil or f.CNAME ~= nil then return f end
  elseif f[rtype] ~= nil then
    return f
  end
end

local function holeRecord(fest, name, rtype)
  return festFuer(fest, name, rtype) or eintraege[name]
end

local function loeseA(fest, name, tiefe)
  if (tiefe or 0) > 5 then return nil end
  local r = holeRecord(fest, name, "A")
  if not r then return nil end
  if r.A then return r.A end
  if r.CNAME then return loeseA(fest, r.CNAME, (tiefe or 0) + 1) end
  return nil
end

local function beantworteLokal(fest, name, rtype)
  if rtype == "A" then
    local a = loeseA(fest, name, 0)
    if a then return true, { ip = a, wert = a } end
    return false
  end
  local r = holeRecord(fest, name, rtype)
  if not r then return false end
  if rtype == "CNAME" and r.CNAME then
    return true, { wert = r.CNAME }
  elseif rtype == "MX" and r.MX and #r.MX > 0 then
    local mx = kopieListe(r.MX)
    table.sort(mx, function(x, y) return (x.pref or 10) < (y.pref or 10) end)
    for _, e in ipairs(mx) do e.ip = loeseA(fest, e.host, 0) end
    return true, { wert = mx, ip = mx[1].ip }
  elseif rtype == "SRV" and r.SRV and #r.SRV > 0 then
    local srv = kopieListe(r.SRV)
    table.sort(srv, function(x, y) return (x.prio or 10) < (y.prio or 10) end)
    for _, e in ipairs(srv) do e.ip = loeseA(fest, e.target, 0) end
    return true, { wert = srv, ip = srv[1].ip }
  elseif rtype == "TXT" and r.TXT and #r.TXT > 0 then
    return true, { wert = r.TXT }
  end
  return false
end

ip.starte(function()
  local sock = ip.udp(53)
  print("DNS-Server auf " .. tostring(ip.meineIp()) .. (weiter and (", fragt weiter bei " .. weiter) or "")
    .. " (Strg+T beendet)")

  local function weiterfragen(name, rtype, an, port)
    ip.prozess(function()
      local s = ip.udp()
      s:senden(weiter, 53, { typ = "frage", name = name, rtype = rtype })
      local d = s:empfangen(2)
      s:schliessen()
      if type(d) == "table" and d.typ == "antwort" then
        sock:senden(an, port, { typ = "antwort", name = name, rtype = rtype, ip = d.ip, wert = d.wert })
      else
        sock:senden(an, port, { typ = "antwort", name = name, rtype = rtype, ip = nil, wert = nil })
      end
    end, "dns-weiter")
  end

  while true do
    local d, von, port = sock:empfangen()
    if type(d) == "table" and gueltigerName(d.name) then
      local name = d.name:lower()
      local rtype = type(d.rtype) == "string" and d.rtype:upper() or "A"
      local fest = festeEintraege()

      if d.typ == "frage" then
        local gefunden, ant = beantworteLokal(fest, name, rtype)
        if gefunden then
          sock:senden(von, port, { typ = "antwort", name = name, rtype = rtype, ip = ant.ip, wert = ant.wert })
        elseif not weiter then
          sock:senden(von, port, { typ = "antwort", name = name, rtype = rtype, ip = nil, wert = nil })
        else
          weiterfragen(name, rtype, von, port)
        end
      elseif d.typ == "eintragen" then
        local festRec = festFuer(fest, name, rtype)
        local alt = eintraege[name]
        local owners = (alt and alt.owners) or {}
        local owner = owners[rtype] or (rtype == "A" and alt and (alt.owner or alt.A)) or nil
        if festRec then
          local gleich = (rtype == "A" and festRec.A == von)
          sock:senden(von, port, { typ = "eingetragen", ok = gleich, fehler = "Fester Eintrag" })
        elseif owner and owner ~= von then
          sock:senden(von, port, { typ = "eingetragen", ok = false, fehler = "Eintrag gehoert " .. owner })
        else
          local rec = alt or {}
          rec.owners = rec.owners or {}
          rec.owners[rtype] = von
          if rtype == "A" then
            rec.A = von
          elseif rtype == "CNAME" and type(d.wert) == "string" and gueltigerName(d.wert) then
            rec.CNAME = d.wert:lower()
          elseif rtype == "MX" and type(d.wert) == "table" and gueltigerName(d.wert.host) then
            rec.MX = rec.MX or {}
            local host = d.wert.host:lower()
            local pref = tonumber(d.wert.pref) or 10
            local ersetzt = false
            for _, e in ipairs(rec.MX) do
              if e.host == host then e.pref = pref; ersetzt = true; break end
            end
            if not ersetzt then rec.MX[#rec.MX + 1] = { pref = pref, host = host } end
          elseif rtype == "SRV" and type(d.wert) == "table" and gueltigerName(d.wert.target) and tonumber(d.wert.port) then
            rec.SRV = rec.SRV or {}
            local target = d.wert.target:lower()
            local srv = {
              prio = tonumber(d.wert.prio) or 10,
              weight = tonumber(d.wert.weight) or 0,
              port = tonumber(d.wert.port),
              target = target,
            }
            local ersetzt = false
            for i, e in ipairs(rec.SRV) do
              if e.target == target and e.port == srv.port then rec.SRV[i] = srv; ersetzt = true; break end
            end
            if not ersetzt then rec.SRV[#rec.SRV + 1] = srv end
          elseif rtype == "TXT" and type(d.wert) == "string" then
            rec.TXT = rec.TXT or {}
            rec.TXT[#rec.TXT + 1] = d.wert:sub(1, 255)
          else
            sock:senden(von, port, { typ = "eingetragen", ok = false, fehler = "Ungueltiger Record" })
            rec = nil
          end
          if rec then
            eintraege[name] = rec
            speichere(EINTRAEGE, eintraege)
            sock:senden(von, port, { typ = "eingetragen", ok = true })
            if not alt then print(os.date("%H:%M") .. "  " .. name .. " (" .. rtype .. ") -> " .. von) end
          end
        end
      end
    end
  end
end)
