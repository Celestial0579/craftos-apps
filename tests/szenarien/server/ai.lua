-- AI-Gateway 10.0.0.12 mit Backend-Attrappe: http.post wird ersetzt, es geht
-- nichts ins Internet. Die Attrappe prueft, was das Gateway sendet (URL,
-- API-Key, Modell) und antwortet im Format der OpenAI Responses API.
-- Nur Test-Schluessel - keine echten Geheimnisse.
local T = require("t")
periphemu.create("top", "modem")
T.netz("10.0.0.12")
local URL = "http://backend.test/v1/responses"
T.datei("/etc/ai_gateway.cfg", {
  serviceSecret = "test-secret", apiKey = "test-key", baseUrl = URL,
  model = "test-modell", rateLimitPerMin = 8,
})

local function antwort(tbl)
  local text = textutils.serializeJSON(tbl)
  return { readAll = function() return text end, close = function() end }
end

local nr = 0
_G.http = _G.http or {}
http.post = function(url, body, headers)
  local ok, req = pcall(textutils.unserializeJSON, body or "")
  if url ~= URL or not ok or type(req) ~= "table" then
    return nil, "Attrappe: unerwartete Anfrage an " .. tostring(url)
  end
  if type(headers) ~= "table" or headers["Authorization"] ~= "Bearer test-key" then
    return nil, "HTTP 401", antwort({ error = { message = "falscher API-Key" } })
  end
  if req.model == "kaputt" then
    return nil, "HTTP 500", antwort({ error = { message = "Backend kaputt" } })
  end
  -- Werkzeug-Aufruf: erste Runde verlangt das Werkzeug, zweite meldet das Ergebnis
  if type(req.tools) == "table" and #req.tools > 0 then
    if type(req.input) == "string" then
      return antwort({ id = "resp_tool_1", output = { {
        type = "function_call", call_id = "call_1", name = req.tools[1].name, arguments = '{"anzahl":2}',
      } } })
    end
    local erg = type(req.input) == "table" and req.input[1] or {}
    return antwort({ id = "resp_tool_2",
      output_text = "Werkzeug meldet: " .. tostring(erg.output) .. " (nach " .. tostring(req.previous_response_id) .. ")" })
  end
  nr = nr + 1
  local verlauf = req.previous_response_id and (" nach " .. req.previous_response_id) or ""
  return antwort({ id = "resp_" .. nr, output = { { type = "message", content = { {
    type = "output_text", text = "Echo: " .. tostring(req.input) .. verlauf .. " [" .. tostring(req.model) .. "]",
  } } } } })
end

shell.run("/Apps/ai_gateway.lua")
