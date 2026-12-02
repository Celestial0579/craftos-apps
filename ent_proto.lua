-- ent_proto.lua - Gemeinsames NDJSON-Framing, SRV-Discovery & Konfigurations-Helfer
--
-- Wird von allen Enterprise-Clients und -Servern ueber ipstack.lua genutzt.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local P = {}

local nextId = 0
function P.nextReqId()
  nextId = nextId + 1
  return nextId
end

function P.ladeCfg(pfad, vorgabe)
  local cfg = {}
  if type(vorgabe) == "table" then
    for k, v in pairs(vorgabe) do cfg[k] = v end
  end
  if fs.exists(pfad) then
    local f = fs.open(pfad, "r")
    local t = textutils.unserialize(f.readAll() or "")
    f.close()
    if type(t) == "table" then
      for k, v in pairs(t) do cfg[k] = v end
    end
  end
  return cfg
end

function P.speichereCfg(pfad, cfg)
  local dir = fs.getDir(pfad)
  if dir ~= "" and not fs.exists(dir) then fs.makeDir(dir) end
  local f = fs.open(pfad, "w")
  f.write(textutils.serialize(cfg))
  f.close()
end

function P.sendMsg(sock, tbl)
  if not sock or not sock:offen() then return false, "Verbindung geschlossen" end
  local ok, json = pcall(textutils.serializeJSON, tbl)
  if not ok or type(json) ~= "string" then
    return false, "JSON-Serialisierung fehlgeschlagen"
  end
  json = json:gsub("[\r\n]", "")
  return sock:senden(json .. "\n")
end

function P.recvMsg(sock, timeout)
  if not sock then return nil, "Kein Socket" end
  local zeile = sock:zeile(timeout or 15)
  if not zeile then return nil, "Zeitueberschreitung oder Verbindung getrennt" end
  local ok, tbl = pcall(textutils.unserializeJSON, zeile)
  if not ok or type(tbl) ~= "table" then
    return nil, "Ungueltiges JSON"
  end
  return tbl
end

function P.resolveService(ip, srvName, fallbackHost, fallbackPort)
  if ip.aufloesen and srvName then
    local srv = ip.aufloesen(srvName, "SRV")
    if type(srv) == "table" and #srv > 0 then
      local e = srv[1]
      local host = e.ip or e.target
      if host then return host, tonumber(e.port) or fallbackPort end
    end
  end
  return fallbackHost, fallbackPort
end

-- TLS benutzen, sobald dieser Computer der CA vertraut (/etc/tls_ca.pub).
-- Ohne Datei: Klartext wie bisher (Rueckwaertskompatibel, aber abhoerbar).
function P.tlsAktiv()
  return fs.exists("/etc/tls_ca.pub")
end

function P.verbinde(ip, host, port, timeout)
  if P.tlsAktiv() then
    return require("tls").verbinde(ip, host, port, timeout or 8)
  end
  return ip.tcpVerbinde(host, port, timeout or 8)
end

-- Server: TLS-Lauscher, wenn /etc/tls_server.key vorhanden ist.
-- annehmen() liefert rohe TCP-Sockets; P.serverSocket macht im Prozess der
-- Verbindung den Handshake (blockiert so nicht den Lauscher).
function P.lausche(ip, port)
  if fs.exists("/etc/tls_server.key") then
    local l, err = require("tls").lausche(ip, port)
    if not l then error(err, 0) end
    return { annehmen = function(_, s) return l:annehmenRoh(s) end, tls = l.schluessel }
  end
  return ip.tcpLausche(port)
end

function P.serverSocket(lauscher, sock)
  if lauscher.tls then return require("tls").annehmen(sock, lauscher.tls) end
  return sock
end

function P.rpcCall(ip, host, port, req, timeout)
  req.id = req.id or P.nextReqId()
  local sock, err = P.verbinde(ip, host, port, timeout or 8)
  if not sock then return nil, err or "Verbindung fehlgeschlagen" end
  local ok, sErr = P.sendMsg(sock, req)
  if not ok then
    sock:schliessen()
    return nil, sErr
  end
  local resp, rErr = P.recvMsg(sock, timeout or 15)
  sock:schliessen()
  if not resp then return nil, rErr end
  return resp
end

-- ================= Smartcard-Nachrichten =================
-- Was eine NFC-Karte unterschreibt. Festes Praefix + Domain + Benutzer, damit
-- eine Unterschrift nur fuer genau diesen Zweck gilt.
P.KARTEN_PRAEFIX = "ad1"

-- Der DC erkennt den Benutzer am oeffentlichen Schluessel der Karte, deshalb
-- steht hier kein Benutzername (ein Durchziehen genuegt).
function P.scLoginNachricht(domain, challenge)
  return "ad-login:v1:" .. tostring(domain) .. ":" .. tostring(challenge)
end

function P.scEnrollNachricht(domain, uid, nonce)
  return "ad-enroll:v1:" .. tostring(domain) .. ":" .. tostring(uid) .. ":" .. tostring(nonce)
end

-- Sichtbare Kartendaten (nicht geheim, nur damit der Login den Benutzer kennt)
function P.scKartenDaten(domain, uid)
  return P.KARTEN_PRAEFIX .. ":" .. tostring(domain) .. ":" .. tostring(uid)
end

function P.scLeseKartenDaten(daten)
  if type(daten) ~= "string" then return nil end
  local domain, uid = daten:match("^ad1:([%w%.%-]+):([%w_%-]+)$")
  return domain, uid
end

-- ================= Token-Erneuerung =================
-- Nachweis fuer token_renew: HMAC mit dem Erneuerungs-Geheimnis der Sitzung
-- (bekommt nur der angemeldete Rechner, nie ein Dienst) ueber diese Nachricht.
function P.renewNachricht(challenge)
  return "ad-renew:v1:" .. tostring(challenge)
end

function P.errResp(id, code, err)
  return { id = id, ok = false, code = code or "ERR_INTERNAL", err = err or "Fehler" }
end

function P.okResp(id, extra)
  local r = { id = id, ok = true }
  if type(extra) == "table" then
    for k, v in pairs(extra) do r[k] = v end
  end
  return r
end

return P
