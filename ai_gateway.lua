-- ai_gateway.lua - Zentrales AI-Gateway (TCP-Port 8080, OpenAI Responses API)
--
--   ai_gateway [port]
--
-- Haelt den API-Key ausschliesslich auf dem Server (/etc/ai_gateway.cfg).
-- Clients und Turtles authentifizieren sich mit ihrem AD-Session-Token.

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local proto = require("ent_proto")

local args = { ... }
local CFG_PATH = "/etc/ai_gateway.cfg"

local cfg = proto.ladeCfg(CFG_PATH, {
  domain = "ad.local",
  host = "ai.ad.local",
  port = tonumber(args[1]) or 8080,
  dcHost = "dc.ad.local",
  dcPort = 389,
  serviceSecret = "",
  baseUrl = "https://api.openai.com/v1/responses",
  apiKey = "",
  model = "gpt-5-mini",
  rateLimitPerMin = 20,
  maxOutputTokens = 1024,
})
if not fs.exists(CFG_PATH) then proto.speichereCfg(CFG_PATH, cfg) end

if not http then
  printError("HTTP ist in CC:Tweaked deaktiviert - AI-Gateway benoetigt HTTP.")
  return
end

local function nowMs() return os.epoch("utc") end

-- ================= Token-Validierung & Rate-Limit =================
local tokenCache = {}
local rateWindow = {} -- uid -> { timestamps_ms... }

local function pruefeToken(tok)
  if type(tok) ~= "string" or tok == "" then return nil end
  local now = nowMs()
  local c = tokenCache[tok]
  if c then
    if now < c.cachedUntil and now < c.expiresAt then return c end
    tokenCache[tok] = nil
  end
  local dcHost, dcPort = proto.resolveService(ip, "_ldap._tcp." .. cfg.domain, cfg.dcHost, cfg.dcPort)
  local resp = proto.rpcCall(ip, dcHost, dcPort, {
    op = "token_introspect",
    token = tok,
    serviceSecret = cfg.serviceSecret,
  }, 8)
  if not resp or not resp.ok or not resp.valid then return nil end
  local info = { uid = resp.uid, expiresAt = resp.expiresAt or (now + 60000), cachedUntil = now + 15000 }
  tokenCache[tok] = info
  return info
end

local function pruefeRateLimit(uid)
  local now = nowMs()
  local win = rateWindow[uid] or {}
  local neu = {}
  for _, ts in ipairs(win) do
    if (now - ts) < 60000 then neu[#neu + 1] = ts end
  end
  if #neu >= (cfg.rateLimitPerMin or 20) then
    rateWindow[uid] = neu
    return false
  end
  neu[#neu + 1] = now
  rateWindow[uid] = neu
  return true
end

-- ================= OpenAI Responses API =================
local function parseResponse(rawJson)
  local ok, data = pcall(textutils.unserializeJSON, rawJson)
  if not ok or type(data) ~= "table" then
    return nil, "Antwort ist kein gueltiges JSON"
  end
  if data.error then
    return nil, (type(data.error) == "table" and data.error.message) or tostring(data.error)
  end
  local textParts = {}
  local toolCalls = {}
  if type(data.output_text) == "string" and data.output_text ~= "" then
    textParts[#textParts + 1] = data.output_text
  end
  if type(data.output) == "table" then
    for _, item in ipairs(data.output) do
      if type(item) == "table" then
        if item.type == "message" and type(item.content) == "table" then
          for _, part in ipairs(item.content) do
            if type(part) == "table" and (part.type == "output_text" or part.type == "text") and part.text then
              if data.output_text == nil or data.output_text == "" then
                textParts[#textParts + 1] = part.text
              end
            end
          end
        elseif item.type == "function_call" then
          local argsTbl = item.arguments
          if type(argsTbl) == "string" then
            local aok, parsed = pcall(textutils.unserializeJSON, argsTbl)
            if aok and type(parsed) == "table" then argsTbl = parsed end
          end
          toolCalls[#toolCalls + 1] = {
            call_id = item.call_id or item.id,
            name = item.name,
            arguments = argsTbl,
          }
        end
      end
    end
  end
  return {
    response_id = data.id,
    output_text = table.concat(textParts, "\n"),
    tool_calls = toolCalls,
  }
end

local function verarbeite(req)
  local id = req.id
  if req.op ~= "ai_respond" then
    return proto.errResp(id, "ERR_BAD_REQUEST", "Unbekannte Operation")
  end
  local user = pruefeToken(req.token)
  if not user then
    return proto.errResp(id, "ERR_AUTH", "Ungueltiges oder abgelaufenes AD-Token")
  end
  if not pruefeRateLimit(user.uid) then
    return proto.errResp(id, "ERR_RATE_LIMIT", "Rate-Limit ueberschritten")
  end
  if not cfg.apiKey or cfg.apiKey == "" then
    return proto.errResp(id, "ERR_INTERNAL", "Kein API-Key in " .. CFG_PATH .. " hinterlegt")
  end

  local body = {
    model = req.model or cfg.model,
    input = req.input,
    max_output_tokens = tonumber(req.max_output_tokens) or cfg.maxOutputTokens or 1024,
  }
  if req.instructions then body.instructions = req.instructions end
  if req.tools then body.tools = req.tools end
  if req.previous_response_id then body.previous_response_id = req.previous_response_id end

  local okJ, jsonBody = pcall(textutils.serializeJSON, body)
  if not okJ then return proto.errResp(id, "ERR_BAD_REQUEST", "Ungueltige Eingabe") end

  local headers = {
    ["Content-Type"] = "application/json",
    ["Authorization"] = "Bearer " .. cfg.apiKey,
  }
  local r, herr, errResp = http.post(cfg.baseUrl, jsonBody, headers)
  if not r then
    local msg = tostring(herr)
    if errResp then
      local et = errResp.readAll()
      errResp.close()
      if et and et ~= "" then msg = msg .. ": " .. et:sub(1, 200) end
    end
    return proto.errResp(id, "ERR_INTERNAL", msg)
  end
  local raw = r.readAll()
  r.close()
  local parsed, perr = parseResponse(raw or "")
  if not parsed then return proto.errResp(id, "ERR_INTERNAL", perr) end
  return proto.okResp(id, parsed)
end

local function bediene(sock)
  while sock:offen() do
    local req = proto.recvMsg(sock, 60)
    if not req then break end
    local ok, resp = pcall(verarbeite, req)
    if not ok then resp = proto.errResp(req.id, "ERR_INTERNAL", tostring(resp)) end
    proto.sendMsg(sock, resp)
  end
  sock:schliessen()
end

ip.starte(function()
  print("AI-Gateway auf " .. tostring(ip.meineIp()) .. ":" .. cfg.port .. " -> " .. cfg.baseUrl)
  -- Im DNS eintragen; startet der DNS-Server spaeter, im Hintergrund
  -- weiter versuchen, bis es klappt
  local function dnsEintragen()
    local okA = ip.dnsEintragen(cfg.host)
    local okSrv = ip.dnsEintragen("_ai._tcp." .. cfg.domain, "SRV", {
      prio = 10, weight = 10, port = cfg.port, target = cfg.host
    })
    if okA and okSrv then
      print("DNS: " .. cfg.host .. " + _ai._tcp." .. cfg.domain)
      return true
    end
  end
  if not dnsEintragen() then
    ip.prozess(function() repeat os.sleep(5) until dnsEintragen() end, "ai-dns")
  end
  if cfg.apiKey == "" then
    printError("Hinweis: Bitte apiKey in " .. CFG_PATH .. " eintragen.")
  end

  local lauscher = proto.lausche(ip, cfg.port)
  print(lauscher.tls and "TLS aktiv (verschluesselt)." or "WARNUNG: ohne TLS - Verkehr ist abhoerbar (tls_ca ausstellen).")
  print("Bereit (Strg+T beendet).")
  while true do
    local s = lauscher:annehmen()
    if s then ip.prozess(function()
      local t = proto.serverSocket(lauscher, s)
      if t then bediene(t) end
    end, "ai-conn") end
  end
end)
