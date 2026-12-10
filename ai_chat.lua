-- ai_chat.lua - Desktop- & Terminal-App fuer AI-Chat und Log-Analyse
--
-- Befehle im Chat:
--   /log <pfad>   - Datei (z. B. /net/public/server.log) laden und analysieren
--   /clear        - Verlauf zuruecksetzen
--   /quit         - Beenden

if not package.path:find("/Apps/?.lua", 1, true) then
  package.path = package.path .. ";/Apps/?.lua;/Apps/?/init.lua"
end

local ip = require("ipstack")
local ad = require("ad_client")
local ai = require("ai_client")

ip.starte(function()
  if not ad.isLoggedIn() then
    if fs.exists("/etc/ad_machine.key") then
      local ok, err = ad.loginService("/etc/ad_machine.key")
      if not ok then
        printError("Anmeldung mit /etc/ad_machine.key fehlgeschlagen: " .. tostring(err))
        return
      end
    else
      write("AD-Benutzer: ")
      local u = read()
      write("Passwort: ")
      local p = read("*")
      local ok, err = ad.login(u, p)
      if not ok then printError(err); return end
    end
  end

  term.setBackgroundColor(colors.black)
  term.clear()
  term.setCursorPos(1, 1)
  local sitzung = ad.getSession()
  if not sitzung then printError("Nicht angemeldet."); return end
  print("=== Enterprise AI-Chat (" .. sitzung.user.uid .. ") ===")
  print("Befehle: /log <pfad>, /clear, /quit")
  print("")

  local prevId = nil
  while true do
    if term.isColor() then term.setTextColor(colors.yellow) end
    write("Du> ")
    term.setTextColor(colors.white)
    local line = read()
    if not line or line == "/quit" then break end
    if line == "/clear" then
      prevId = nil
      print("Verlauf geleert.")
    elseif line:sub(1, 5) == "/log " then
      local pfad = line:sub(6):match("^%s*(.-)%s*$")
      if not fs.exists(pfad) or fs.isDir(pfad) then
        printError("Datei nicht gefunden: " .. pfad)
      else
        local f = fs.open(pfad, "r")
        local txt = f.readAll() or ""
        f.close()
        if #txt > 6000 then txt = txt:sub(-6000) end
        print("Analysiere " .. pfad .. " ...")
        local ans, resp = ai.ask("Analysiere folgende Log-Datei auf Fehler und Ursachen:\n\n" .. txt, {
          previous_response_id = prevId,
        })
        if ans then
          prevId = type(resp) == "table" and resp.response_id or prevId
          if term.isColor() then term.setTextColor(colors.cyan) end
          print("AI> " .. ans)
          term.setTextColor(colors.white)
        else
          printError(tostring(resp))
        end
      end
    elseif line ~= "" then
      local ans, resp = ai.ask(line, { previous_response_id = prevId })
      if ans then
        prevId = type(resp) == "table" and resp.response_id or prevId
        if term.isColor() then term.setTextColor(colors.cyan) end
        print("AI> " .. ans)
        term.setTextColor(colors.white)
      else
        printError(tostring(resp))
      end
    end
  end
end)
