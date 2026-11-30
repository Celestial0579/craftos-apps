-- Syntax-Pruefung: jede Datei aus dem Repo muss sich in CraftOS laden lassen
-- (nur kompilieren, nicht ausfuehren) und darf keine Floppy-Reste enthalten.
local T = require("t")

T.lauf(function()
  local dateien = fs.list("/Apps")
  table.sort(dateien)
  for _, name in ipairs(dateien) do
    if name:match("%.lua$") then
      local fn, err = loadfile("/Apps/" .. name)
      T.check("Syntax " .. name, fn ~= nil, err)
    end
  end

  -- Floppy-Smartcard ist ersetzt: keine Reste im Login-Pfad
  for _, name in ipairs({ "desktop.lua", "ad_client.lua", "ad_dc.lua", "smartcard.lua" }) do
    local f = fs.open("/Apps/" .. name, "r")
    local text = f.readAll()
    f.close()
    T.check("Keine Floppy-Reste in " .. name, not text:find("diskId", 1, true) and not text:find("disk_eject", 1, true))
  end
end)
