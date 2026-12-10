-- Domain Controller 10.0.0.12 ohne TLS mit Standard-Einstellung: Das
-- Erneuerungs-Geheimnis geht nicht im Klartext ueber das Netz.
require("testdc").starte(3600, {
  ip = "10.0.0.12",
  cfg = { domain = "klar.local", host = "dc.klar.local", erneuerungOhneTls = false },
})
