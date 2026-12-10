-- DC 10.0.0.10 wie im Szenario server, aber nur mit TLS (Test-CA):
-- Pocket-Computer muessen TLS sprechen
require("testca").server("dc.ad.local", "10.0.0.10")
shell.run("/test/server/dc.lua")
