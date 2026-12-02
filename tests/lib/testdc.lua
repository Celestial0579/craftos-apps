-- tests/lib/testdc.lua - Domain Controller 10.0.0.10 mit vorbereiteter
-- Test-Datenbank (fuer die Rollen server/dc.lua und server/dc_kurz.lua).
-- Nur Testpasswoerter - keine echten Geheimnisse.
--   require("testdc").starte(tokenTtl)
local T = require("t")

local M = {}

function M.starte(tokenTtl)
  periphemu.create("top", "modem")
  T.netz("10.0.0.10")
  require("mock_cp").accelerator()
  local k = require("ent_krypto")

  local function benutzer(uid, pw, gruppen)
    local s = k.randomHex(8)
    return {
      uid = uid, dn = "CN=" .. uid .. ",OU=Users,DC=ad,DC=local", displayName = uid,
      salt = s, iter = 200, passHash = k.kdf(pw, s, 200), groups = gruppen, disabled = false,
    }
  end

  local alt = benutzer("legacy", "legacypw", { "Domain Users" })
  alt.smartcard = { diskId = 3, cardPubHash = string.rep("a", 64), enabled = true, fails = 0 }

  T.datei("/var/ad/db.dat", {
    dcSecret = k.randomHex(32),
    users = {
      admin = benutzer("admin", "admin123", { "Domain Admins", "Domain Users" }),
      alice = benutzer("alice", "alicepw", { "Domain Users" }),
      bob = benutzer("bob", "bobpw", { "Domain Users" }),
      legacy = alt,
    },
    computers = {},
    groups = {
      ["Domain Admins"] = { cn = "Domain Admins", members = { "admin" } },
      ["Domain Users"] = { cn = "Domain Users", members = { "admin", "alice", "bob", "legacy" } },
      Turtles = { cn = "Turtles", members = {} },
    },
    gpos = { {
      id = "default_domain", name = "Default Domain Policy", target = "all", priority = 10,
      settings = {
        netDrives = { { share = "public", label = "Public" } },
        pathExtra = { "/net/apps" }, roamingProfile = true, lockdown = {},
      },
    } },
  })
  T.datei("/etc/ad_dc.cfg", {
    domain = "ad.local", host = "dc.ad.local", port = 389, tokenTtl = tokenTtl or 3600,
    iter = 200, serviceSecret = "test-secret", maxSmartcardFails = 3,
    maxPasswordFails = 3, pinIter = 50,
  })
  shell.run("/Apps/ad_dc.lua")
end

return M
