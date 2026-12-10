-- Test-Client 10.0.0.100: Grenzen einer AD-Sitzung
--   * ohne TLS gibt der DC kein Erneuerungs-Geheimnis aus (Standard)
--   * mit TLS verlaengert der Client das Token, aber nur bis zur Hoechstdauer
local T = require("t")
periphemu.create("top", "modem")
periphemu.create("left", "drive")
peripheral.call("left", "insertDisk", 1)
T.netz("10.0.0.100")
T.datei("/etc/ad.cfg", { domain = "ad.local", dcHost = "dc.ad.local", dcPort = 389 })

local ip = require("ipstack")
local proto = require("ent_proto")
local krypto = require("ent_krypto")
local ad = require("ad_client")

-- Passwort-Anmeldung direkt per RPC (ohne ad_client). Rueckgabe: Antwort
-- von auth_verify oder nil, wenn der DC (noch) nicht antwortet
local function anmeldung(host, uid, pw)
  local ch = proto.rpcCall(ip, host, 389, { op = "auth_challenge", uid = uid, computerId = os.getComputerID() }, 10)
  if not (ch and ch.ok) then return nil end
  local ph = krypto.kdf(pw, ch.salt, ch.iter)
  return proto.rpcCall(ip, host, 389, { op = "auth_verify", uid = uid, computerId = os.getComputerID(),
    mode = "password", challenge = ch.challenge, proof = krypto.hmacSha256(ph, ch.challenge) }, 10)
end

ip.starte(function()
  T.lauf(function()
    -- ===== DC ohne TLS (Standard): kein Erneuerungs-Geheimnis =====
    local r
    T.warteBis(function() r = anmeldung("10.0.0.12", "alice", "alicepw"); return r end, 60)
    T.check("Ohne TLS: Anmeldung klappt", r and r.ok, r and r.err)
    T.check("Ohne TLS: kein Erneuerungs-Geheimnis in der Antwort", r and r.ok and r.renewSecret == nil)
    local ch = r and r.ok and proto.rpcCall(ip, "10.0.0.12", 389, { op = "token_renew_challenge", token = r.token }, 10)
    T.check("Ohne TLS: Token laesst sich nicht verlaengern", ch and not ch.ok, ch and ch.err)

    -- ===== DC mit TLS: Token 8 s, Sitzung hoechstens 20 s =====
    -- Ab hier vertraut der Client der CA: ent_proto verbindet per TLS
    T.warteBis(function() return fs.exists("/disk/tls_ca.pub") end, 60)
    fs.copy("/disk/tls_ca.pub", "/etc/tls_ca.pub")
    local ok, err
    T.warteBis(function() ok, err = ad.login("alice", "alicepw"); return ok end, 60)
    local s = ad.getSession()
    T.check("TLS: Anmeldung mit Erneuerungs-Geheimnis", ok and s ~= nil and krypto.istHex(s.renewSecret, 64), err)
    if not s then return end
    local ablauf0, bis = s.expiresAt, s.sitzungBis
    T.check("TLS: DC nennt das Ende der Sitzung (Anmeldung + 20 s)",
      type(bis) == "number" and math.abs(bis - (os.epoch("utc") + 20000)) < 3000, tostring(bis))

    -- Der Hintergrunddienst verlaengert bei 80 % der Laufzeit (wie im Desktop)
    ip.prozess(ad.daemon, "ad")
    T.warteBis(function() return os.epoch("utc") > ablauf0 + 1500 end, 15)
    local s1 = ad.getSession()
    T.check("TLS: Sitzung ueber die Token-Laufzeit hinaus verlaengert",
      s1 ~= nil and s1.token == s.token and s1.expiresAt > ablauf0)
    -- Spaetestens bei der Hoechstdauer ist Schluss
    T.warteBis(function() local x = ad.getSession(); return x and x.expiresAt >= bis end, 10)
    local s2 = ad.getSession()
    T.check("TLS: Verlaengerung endet bei der Hoechstdauer", s2 ~= nil and s2.expiresAt == bis,
      s2 and (s2.expiresAt - bis) or "keine Sitzung")
    local okR, errR = ad.erneuern()
    T.check("TLS: DC lehnt weitere Verlaengerung ab",
      not okR and tostring(errR):find("Hoechstdauer", 1, true) ~= nil, errR)
    T.warteBis(function() return ad.getSession() == nil end, 12)
    T.check("TLS: Sitzung endet bei der Hoechstdauer", ad.getSession() == nil and os.epoch("utc") >= bis)
  end)
end)
