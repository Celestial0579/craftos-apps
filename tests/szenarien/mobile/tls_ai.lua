-- AI-Gateway 10.0.0.12 wie im Szenario server, aber nur mit TLS (Test-CA);
-- fragt den DC ebenfalls ueber TLS
require("testca").server("ai.ad.local", "10.0.0.12")
shell.run("/test/server/ai.lua")
