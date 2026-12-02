-- SMB-Server 10.0.0.11 wie im Szenario server, aber nur mit TLS (Test-CA);
-- fragt den DC ebenfalls ueber TLS
require("testca").server("smb.ad.local", "10.0.0.11")
shell.run("/test/server/smb.lua")
