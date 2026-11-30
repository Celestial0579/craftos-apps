-- ai_client.lua - Client-Bibliothek fuer das zentrale AI-Gateway (Desktop & Turtles)

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local proto = require("ent_proto")
local ad = require("ad_client")

local M = {}
local CFG_PATH = "/etc/ai.cfg"

local function ladeCfg()
  return proto.ladeCfg(CFG_PATH, {
    domain = "ad.local",
    host = "ai.ad.local",
    port = 8080,
  })
end

function M.respond(opts)
  local tok = ad.getToken()
  if not tok then return nil, "Nicht am AD angemeldet" end
  local cfg = ladeCfg()
  local host, port = proto.resolveService(ip, "_ai._tcp." .. cfg.domain, cfg.host, cfg.port)
  local req = {
    op = "ai_respond",
    token = tok,
    input = opts.input,
    instructions = opts.instructions,
    model = opts.model,
    tools = opts.tools,
    previous_response_id = opts.previous_response_id,
    max_output_tokens = opts.max_output_tokens,
  }
  local resp, err = proto.rpcCall(ip, host, port, req, opts.timeout or 45)
  if not resp then return nil, err end
  if not resp.ok then return nil, resp.err or "AI-Fehler" end
  return resp
end

function M.ask(prompt, opts)
  opts = opts or {}
  opts.input = prompt
  local resp, err = M.respond(opts)
  if not resp then return nil, err end
  return resp.output_text, resp
end

-- Tool-Calling-Schleife (z. B. fuer Turtles)
function M.runWithTools(prompt, tools, executor, opts)
  opts = opts or {}
  local maxSteps = opts.maxSteps or 5
  local resp, err = M.respond({
    input = prompt,
    instructions = opts.instructions,
    tools = tools,
    model = opts.model,
  })
  if not resp then return nil, err end

  for _ = 1, maxSteps do
    local calls = resp.tool_calls
    if type(calls) ~= "table" or #calls == 0 then
      return resp.output_text, resp
    end
    local outputs = {}
    for _, tc in ipairs(calls) do
      local okExec, res = pcall(executor, tc.name, tc.arguments)
      local outStr = okExec and (type(res) == "string" and res or textutils.serializeJSON(res)) or ("Fehler: " .. tostring(res))
      outputs[#outputs + 1] = {
        type = "function_call_output",
        call_id = tc.call_id,
        output = outStr,
      }
    end
    resp, err = M.respond({
      input = outputs,
      previous_response_id = resp.response_id,
      tools = tools,
      instructions = opts.instructions,
      model = opts.model,
    })
    if not resp then return nil, err end
  end
  return resp.output_text, resp
end

return M
