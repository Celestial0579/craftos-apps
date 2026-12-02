-- fackeln_kern.lua - Rechenkern fuer fackeln.lua
--
-- Licht, Spawnstellen und die Verteilung der Lichter. Reine Rechnung ohne
-- Turtle-Aufrufe, damit sie sich in CraftOS-PC testen laesst.
--
-- Grundlagen (am Quellcode von Minecraft 1.21.1 geprueft, siehe docs/fackeln.md):
--   * Monster pruefen das Blocklicht der Zelle, in der sie stehen.
--     Oberwelt und End: ab Blocklicht 1 spawnen dort keine Monster mehr.
--     Nether: erst ab Licht 8 - und viele Nether-Monster achten gar nicht darauf.
--   * Spawnzelle: die Zelle und die Zelle darueber ohne volle Kollision,
--     darunter ein Block mit fester Oberseite.
--   * Blocklicht sinkt je Schritt um 1, auch durch Wasser, Laub, Glas,
--     Zaeune usw.; volle Bloecke halten es auf. Fackel 14, Laterne 15,
--     Seelenfackel und Seelenlaterne 10.
--
-- Koordinaten sind relativ zum Startpunkt der Turtle: x = vorne,
-- z = rechts, y = oben. Eine Zelle wird als Zahl (Schluessel) gespeichert.

local K = {}

-- ================= Koordinaten =================
local B = 4096
local H = 2048
local BB = B * B
K.B, K.BB = B, BB

function K.schluessel(x, y, z)
  return ((x + H) * B + (y + H)) * B + (z + H)
end

function K.koord(k)
  local z = k % B
  k = (k - z) / B
  local y = k % B
  local x = (k - y) / B
  return x - H, y - H, z - H
end

-- Richtung 0 = vorne (+x), 1 = rechts (+z), 2 = hinten, 3 = links
K.DX = { [0] = 1, 0, -1, 0 }
K.DZ = { [0] = 0, 1, 0, -1 }
K.DK = { [0] = BB, 1, -BB, -1 }
K.OBEN, K.UNTEN = B, -B
local N6 = { BB, -BB, 1, -1, B, -B }
K.N6 = N6
local DK = K.DK

-- ================= Rechenpausen =================
-- CC bricht Programme ab, die zu lange nicht abgeben. Lange Rechnungen
-- rufen K.atme() regelmaessig auf.
local atemZaehler = 0
function K.atme(n)
  atemZaehler = atemZaehler + (n or 1)
  if atemZaehler >= 20000 then
    atemZaehler = 0
    if os and os.queueEvent and os.pullEvent then
      os.queueEvent("fackeln_atme")
      os.pullEvent("fackeln_atme")
    end
  end
end

-- ================= Lichtbloecke, die die Turtle setzt =================
K.LICHTER = {
  fackel        = { item = "minecraft:torch",        licht = 14, art = "fackel",  name = "Fackel",
                    mehrzahl = "Fackeln" },
  seelenfackel  = { item = "minecraft:soul_torch",   licht = 10, art = "fackel",  name = "Seelenfackel",
                    mehrzahl = "Seelenfackeln" },
  laterne       = { item = "minecraft:lantern",      licht = 15, art = "laterne", name = "Laterne",
                    mehrzahl = "Laternen" },
  seelenlaterne = { item = "minecraft:soul_lantern", licht = 10, art = "laterne", name = "Seelenlaterne",
                    mehrzahl = "Seelenlaternen" },
}
K.LICHT_REIHE = { "fackel", "laterne", "seelenfackel", "seelenlaterne" }

-- Block, den das Item ergibt (fuer die Karte)
K.LICHT_BLOCK = {
  ["minecraft:torch"] = "minecraft:torch", ["minecraft:soul_torch"] = "minecraft:soul_torch",
  ["minecraft:lantern"] = "minecraft:lantern", ["minecraft:soul_lantern"] = "minecraft:soul_lantern",
}

function K.lichtNachItem(name)
  for key, l in pairs(K.LICHTER) do
    if l.item == name then return key, l end
  end
end

-- ================= Blockklassen =================
-- Felder einer Klasse:
--   luft        Luft: die Turtle darf hinein
--   durch       Blocklicht geht durch (sinkt um 1 wie in Luft)
--   licht       eigenes Blocklicht (nur dauerhafte Quellen, sonst 0)
--   voll        volle Kollision: in und unter so einer Zelle spawnt nichts
--   boden       Monster koennen oben drauf spawnen
--   haelt       Mitte oben traegt eine stehende Fackel/Laterne
--   wand        Seiten tragen eine Wandfackel
--   decke       Mitte unten traegt eine haengende Laterne
--   spawnzelle  ein Monster kann in dieser Zelle stehen (Luft, Gras, Blumen ...)
--   ersetzbar   Turtle wuerde den Block beim Hineinfahren/Setzen zerstoeren
--   fluessig    Wasser, Lava
--   eigen       Fackel oder Laterne (wie sie die Turtle setzt)
local KL = {}
local NACH_SIG = {}
local MEMO = {}
K.KL = KL

local FELDER = { "luft", "durch", "voll", "boden", "haelt", "wand", "decke",
                 "spawnzelle", "ersetzbar", "fluessig", "eigen" }
local KUERZEL = { luft = "a", durch = "d", voll = "v", boden = "b", haelt = "h", wand = "w",
                  decke = "c", spawnzelle = "s", ersetzbar = "e", fluessig = "f", eigen = "t" }

local function signatur(r)
  local t = {}
  for _, f in ipairs(FELDER) do
    if r[f] then t[#t + 1] = KUERZEL[f] end
  end
  return r.name .. "/" .. table.concat(t) .. "/" .. r.licht
end

local function anmelden(r)
  for _, f in ipairs(FELDER) do r[f] = r[f] and true or false end
  r.sig = signatur(r)
  local id = NACH_SIG[r.sig]
  if id then return id end
  id = #KL + 1
  KL[id] = r
  NACH_SIG[r.sig] = id
  return id
end

-- Klasse 1 = Luft (inspect liefert fuer Luft keinen Block)
K.LUFT = anmelden({ name = "minecraft:air", licht = 0, luft = true, durch = true, spawnzelle = true })

function K.klasseAusSig(sig)
  local id = NACH_SIG[sig]
  if id then return id end
  local name, fl, licht = sig:match("^(.-)/(%a*)/(%d+)$")
  if not name then return nil end
  local r = { name = name, licht = tonumber(licht) }
  for f, c in pairs(KUERZEL) do r[f] = fl:find(c, 1, true) ~= nil end
  return anmelden(r)
end

local LUFT_NAMEN = { air = true, cave_air = true, void_air = true }

-- dauerhafte Lichtquellen (Werte aus Blocks.<clinit> von 1.21.1). Quellen,
-- die ausgehen koennen (Ofen, Redstone, Kerzen, Feuer, Lagerfeuer,
-- Kupferlampe, Leuchtbeeren ...), zaehlen 0 - sicher ist sicher.
local DAUERLICHT = {
  torch = 14, wall_torch = 14, soul_torch = 10, soul_wall_torch = 10,
  lantern = 15, soul_lantern = 10, glowstone = 15, sea_lantern = 15,
  jack_o_lantern = 15, shroomlight = 15, beacon = 15, conduit = 15,
  end_rod = 14, end_gateway = 15, end_portal = 15, lava = 15, lava_cauldron = 15,
  ochre_froglight = 15, verdant_froglight = 15, pearlescent_froglight = 15,
  crying_obsidian = 10, nether_portal = 11, glow_lichen = 7, enchanting_table = 7,
  ender_chest = 7, magma_block = 3, amethyst_cluster = 5, large_amethyst_bud = 4,
  medium_amethyst_bud = 2, small_amethyst_bud = 1, sculk_catalyst = 6,
  brewing_stand = 1, brown_mushroom = 1, dragon_egg = 1, end_portal_frame = 1,
}

local EIGEN = { torch = true, wall_torch = true, soul_torch = true, soul_wall_torch = true,
                lantern = true, soul_lantern = true }

-- Pflanzen und Aehnliches: keine Kollision, Monster koennen darin stehen
local PFLANZEN = {
  "^short_grass$", "^tall_grass$", "^grass$", "^fern$", "^large_fern$", "^dead_bush$",
  "^seagrass$", "^tall_seagrass$", "^vine$", "^glow_lichen$", "^sculk_vein$", "^pink_petals$",
  "^dandelion$", "^poppy$", "^blue_orchid$", "^allium$", "^azure_bluet$", "_tulip$",
  "^oxeye_daisy$", "^cornflower$", "^lily_of_the_valley$", "^wither_rose$", "^torchflower$",
  "^sunflower$", "^lilac$", "^rose_bush$", "^peony$", "^pitcher_plant$", "_sapling$",
  "^sweet_berry_bush$", "^brown_mushroom$", "^red_mushroom$", "^crimson_fungus$",
  "^warped_fungus$", "^crimson_roots$", "^warped_roots$", "^hanging_roots$",
  "^nether_sprouts$", "^sugar_cane$", "^kelp$", "^kelp_plant$", "^bamboo_sapling$",
  "^spore_blossom$", "^small_dripleaf$", "^cave_vines$", "^cave_vines_plant$",
  "^twisting_vines$", "^twisting_vines_plant$", "^weeping_vines$", "^weeping_vines_plant$",
  "^wheat$", "^carrots$", "^potatoes$", "^beetroots$", "^melon_stem$", "^pumpkin_stem$",
  "^attached_melon_stem$", "^attached_pumpkin_stem$", "^nether_wart$", "^torchflower_crop$",
  "^pitcher_crop$", "^cobweb$",
}

-- Ersetzbar (Turtle zerstoert sie beim Hineinfahren): zusaetzlich zum Tag
-- minecraft:replaceable
local ERSETZBAR = {
  short_grass = true, tall_grass = true, grass = true, fern = true, large_fern = true,
  dead_bush = true, seagrass = true, tall_seagrass = true, vine = true, glow_lichen = true,
  sculk_vein = true, snow = true, water = true, lava = true, bubble_column = true, fire = true,
  soul_fire = true, light = true, structure_void = true, crimson_roots = true,
  warped_roots = true, nether_sprouts = true, hanging_roots = true,
}

-- Teilbloecke ohne volle Kollision (Vanilla), Licht geht durch
local TEIL = {
  "_pane$", "_fence$", "_fence_gate$", "_wall$", "^iron_bars$", "^chain$", "_door$", "_trapdoor$",
  "carpet$", "_button$", "_pressure_plate$", "_sign$", "_banner$", "rail$", "_bed$", "candle$",
  "_head$", "_skull$", "^ladder$", "^lever$", "^flower_pot$", "^potted_", "^scaffolding$",
  "^end_rod$", "^lightning_rod$", "^pointed_dripstone$", "^amethyst_cluster$", "_amethyst_bud$",
  "^redstone_wire$", "^repeater$", "^comparator$", "^tripwire$", "^tripwire_hook$",
  "_coral_fan$", "_coral_wall_fan$", "_coral$", "cake$", "^brewing_stand$", "^conduit$",
  "torch$", "^lantern$", "^soul_lantern$", "^campfire$", "^soul_campfire$", "^hopper$",
  "cauldron$", "^composter$", "^chest$", "^trapped_chest$", "^ender_chest$", "^bell$",
  "^grindstone$", "anvil$", "^dragon_egg$", "^turtle_egg$", "^sniffer_egg$", "^decorated_pot$",
  "^light$", "^structure_void$", "^big_dripleaf$",
  "^big_dripleaf_stem$", "^lily_pad$", "^frogspawn$", "^sea_pickle$", "^cocoa$",
}

-- Teilbloecke, die Licht ueber ihre Form teilweise abschirmen
-- (useShapeForLightOcclusion in 1.21.1). Sicherheitshalber: lichtdicht.
local LICHTFORM = {
  "_slab$", "_stairs$", "^farmland$", "^dirt_path$", "^daylight_detector$", "^enchanting_table$",
  "^end_portal_frame$", "^lectern$", "^sculk_sensor$", "^calibrated_sculk_sensor$",
  "^sculk_shrieker$", "^stonecutter$", "^piston$", "^sticky_piston$", "^piston_head$",
  "^moving_piston$",
}

-- volle Bloecke, durch die Licht trotzdem geht
local DURCH_VOLL = { "glass$", "_leaves$", "^ice$", "^frosted_ice$", "^slime_block$", "^beacon$",
                     "^spawner$", "^trial_spawner$", "^vault$", "^honey_block$", "^barrier$" }

-- darauf spawnt kein Monster (isValidSpawn in 1.21.1; Magma nur fuer
-- feuerfeste Monster, Leuchtbloecke ab 14 nie)
local NICHT_BODEN = { "glass", "_leaves$", "^ice$", "^frosted_ice$", "^bedrock$", "^barrier$",
                      "^magma_block$" }

-- Laub gibt keinen Halt (getBlockSupportShape = leer): keine Fackel, keine Laterne
local KEIN_HALT = { "_leaves$" }

local function passt(p, liste)
  for _, m in ipairs(liste) do
    if p:find(m) then return true end
  end
  return false
end

local function hatTag(tags, t)
  if type(tags) ~= "table" then return false end
  if tags[t] == true then return true end
  for _, v in pairs(tags) do
    if v == t then return true end
  end
  return false
end

local TEIL_TAGS = { "minecraft:fences", "minecraft:fence_gates", "minecraft:walls", "minecraft:rails",
                    "minecraft:wool_carpets", "minecraft:buttons", "minecraft:pressure_plates",
                    "minecraft:all_signs", "minecraft:banners", "minecraft:candles" }
local PFLANZEN_TAGS = { "minecraft:flowers", "minecraft:small_flowers", "minecraft:saplings",
                        "minecraft:crops" }

local function irgendeinTag(tags, liste)
  for _, t in ipairs(liste) do
    if hatTag(tags, t) then return true end
  end
  return false
end

-- Klasse eines Blocks aus inspect()/scanBlocks(): name, state, tags
function K.klasse(name, state, tags)
  if name == nil then return K.LUFT end
  local st = type(state) == "table" and state or {}
  local mk = name .. "|" .. tostring(st.type) .. "|" .. tostring(st.half) .. "|" .. tostring(st.lit)
    .. "|" .. tostring(st.waterlogged) .. "|" .. tostring(st.pickles) .. "|" .. tostring(st.layers)
    .. "|" .. tostring(st.level) .. "|" .. tostring(st.open)
  local id = MEMO[mk]
  if id then return id end

  local ns, p = name:match("^([^:]+):(.+)$")
  if not ns then ns, p = "minecraft", name end
  local mc = (ns == "minecraft")
  local r = { name = name, licht = 0 }

  if mc and LUFT_NAMEN[p] then
    id = K.LUFT
    MEMO[mk] = id
    return id
  end

  if mc then
    local e = DAUERLICHT[p]
    if p == "sea_pickle" then
      e = (st.waterlogged == true) and (3 * (tonumber(st.pickles) or 1) + 3) or 0
    elseif p == "light" then
      e = tonumber(st.level) or 0
    end
    r.licht = e or 0
    r.eigen = EIGEN[p] or false
  end

  local pflanze = (mc and passt(p, PFLANZEN)) or irgendeinTag(tags, PFLANZEN_TAGS)
  local fluessig = mc and (p == "water" or p == "lava" or p == "bubble_column")
  local schnee = mc and p == "snow"
  local schichten = tonumber(st.layers) or 1
  local lichtform = mc and passt(p, LICHTFORM)
  local teil = pflanze or fluessig or lichtform or (schnee and schichten < 8)
    or (mc and passt(p, TEIL)) or irgendeinTag(tags, TEIL_TAGS)
  local durchVoll = (mc and passt(p, DURCH_VOLL) and not p:find("tinted"))
    or hatTag(tags, "minecraft:leaves")

  r.fluessig = fluessig
  r.ersetzbar = hatTag(tags, "minecraft:replaceable") or (mc and ERSETZBAR[p]) or false
  r.durch = pflanze or fluessig or durchVoll or (teil and not lichtform) or (schnee and schichten < 8)
  r.voll = not teil
  -- in Wasser (auch Seegras, wassergefuellte Bloecke) spawnt hier nichts
  local nass = st.waterlogged == true or (mc and (p == "seagrass" or p == "tall_seagrass"
    or p == "kelp" or p == "kelp_plant" or p == "bubble_column"))
  r.spawnzelle = (pflanze or (schnee and schichten < 8)) and not fluessig and not nass

  local slab = mc and p:find("_slab$") ~= nil
  local stufe = mc and p:find("_stairs$") ~= nil
  local pfosten = mc and (p:find("_fence$") or p:find("_wall$")) ~= nil

  local lauber = (mc and passt(p, KEIN_HALT)) or hatTag(tags, "minecraft:leaves")
  if slab then
    if st.type == "double" then r.voll = true end
    r.boden = st.type ~= "bottom"
    r.haelt = st.type ~= "bottom"
    r.wand = st.type == "double"
    r.decke = st.type ~= "top"
  elseif stufe then
    r.boden = st.half == "top"
    r.haelt = st.half == "top"
    r.wand = false
    r.decke = st.half == "bottom"
  elseif lauber then
    r.boden, r.haelt, r.wand, r.decke = false, false, false, false
  else
    r.boden = r.voll and not (mc and passt(p, NICHT_BODEN)) and r.licht < 14
    r.haelt = r.voll or pfosten
    r.wand = r.voll
    r.decke = r.voll or pfosten or (mc and (p == "chain" or p == "iron_bars"))
    -- obere, geschlossene Falltuer: Oberseite ist fest
    if mc and p:find("_trapdoor$") and st.half == "top" and st.open == false then
      r.boden = true
    end
  end

  id = anmelden(r)
  MEMO[mk] = id
  return id
end

-- Klasse fuer einen gesetzten Lichtblock
function K.klasseLichtItem(item)
  return K.klasse(K.LICHT_BLOCK[item] or item, {}, {})
end

-- ================= Bereich =================
-- b = { x1, x2, y1, y2, z1, z2 [, r2 = Radius^2 einer Kugel um den Start] }
function K.imBereich(b, x, y, z)
  if x < b.x1 or x > b.x2 or y < b.y1 or y > b.y2 or z < b.z1 or z > b.z2 then return false end
  if b.r2 and x * x + y * y + z * z > b.r2 then return false end
  return true
end

function K.imBereichK(b, k)
  local x, y, z = K.koord(k)
  return K.imBereich(b, x, y, z)
end

-- ================= Licht =================
-- Blocklicht aus den bekannten Quellen der Karte. extra = { [k] = Wert }
-- sind gemessene Werte (Untergrenzen), die wie Quellen weiterwirken.
-- Unbekannte Zellen halten Licht auf (lieber zu dunkel als zu hell).
function K.lichtfeld(welt, extra)
  local L = {}
  local eimer = {}
  for i = 1, 15 do eimer[i] = {} end
  local function quelle(k, e)
    if e > 15 then e = 15 end
    if e > 0 and (L[k] or 0) < e then
      L[k] = e
      local b = eimer[e]
      b[#b + 1] = k
    end
  end
  for k, id in pairs(welt) do
    local e = KL[id].licht
    if e > 0 then quelle(k, e) end
  end
  if extra then
    for k, e in pairs(extra) do
      local id = welt[k]
      if id and KL[id].durch then quelle(k, e) end
    end
  end
  local n = 0
  for lvl = 15, 2, -1 do
    local b = eimer[lvl]
    local weiter = lvl - 1
    local ziel = eimer[weiter]
    for i = 1, #b do
      local k = b[i]
      if L[k] == lvl then
        for j = 1, 6 do
          local m = k + N6[j]
          local id = welt[m]
          if id and KL[id].durch and (L[m] or 0) < weiter then
            L[m] = weiter
            ziel[#ziel + 1] = m
          end
        end
        n = n + 1
        if n % 2000 == 0 then K.atme(2000) end
      end
    end
  end
  return L
end

-- ================= Spawnstellen =================
-- Zellen im Bereich, in denen ein Monster stehen koennte. Unbekannt
-- darueber zaehlt als frei (lieber eine Stelle zu viel).
function K.spawnstellen(welt, b)
  local liste = {}
  for k, id in pairs(welt) do
    if KL[id].spawnzelle then
      local unten = welt[k - B]
      if unten and KL[unten].boden then
        local oben = welt[k + B]
        if not (oben and KL[oben].voll) and K.imBereichK(b, k) then
          liste[#liste + 1] = k
        end
      end
    end
  end
  table.sort(liste)
  return liste
end

-- ================= Wege =================
-- Breitensuche ueber bekannte Luft. gesperrt[k] = true: nicht betreten.
-- bereich (optional): nur Zellen darin. Liefert dist[k] und vor[k].
function K.wege(welt, start, gesperrt, maxSchritte, bereich)
  local dist, vor = { [start] = 0 }, {}
  local q, kopf = { start }, 1
  while kopf <= #q do
    local k = q[kopf]
    kopf = kopf + 1
    local d = dist[k] + 1
    if maxSchritte and d > maxSchritte then break end
    for j = 1, 6 do
      local m = k + N6[j]
      if dist[m] == nil then
        local id = welt[m]
        if id and KL[id].luft and not (gesperrt and gesperrt[m])
          and (not bereich or K.imBereichK(bereich, m)) then
          dist[m] = d
          vor[m] = k
          q[#q + 1] = m
        end
      end
    end
    if kopf % 2000 == 0 then K.atme(2000) end
  end
  return dist, vor
end

-- Pfad als Liste von Schluesseln (ohne Start, mit Ziel)
function K.pfad(vor, start, ziel)
  local rueck = {}
  local k = ziel
  while k ~= start do
    rueck[#rueck + 1] = k
    k = vor[k]
    if k == nil then return nil end
  end
  local p = {}
  for i = #rueck, 1, -1 do p[#p + 1] = rueck[i] end
  return p
end

-- ================= Kandidaten =================
-- Zellen, in die ein Lichtblock passt, mit den Standplaetzen der Turtle:
--   art "runter": Turtle steht darueber (placeDown)
--   art "vorne":  Turtle steht daneben und schaut in Richtung f (place)
-- erreichbar = dist-Tabelle von K.wege. opt.verboten = { [k] = true }
function K.kandidaten(welt, b, art, erreichbar, opt)
  opt = opt or {}
  local verboten = opt.verboten or {}
  local liste = {}
  for k, id in pairs(welt) do
    local r = KL[id]
    if (r.luft or (opt.ersetzen and r.ersetzbar and not r.fluessig)) and not verboten[k]
      and K.imBereichK(b, k) then
      local unten = welt[k - B]
      local boden = unten ~= nil and KL[unten].haelt
      local decke = false
      local wand = false
      if art == "laterne" then
        local o = welt[k + B]
        decke = o ~= nil and KL[o].decke
      else
        for f = 0, 3 do
          local w = welt[k + DK[f]]
          if w and KL[w].wand then wand = true; break end
        end
      end
      local stellen = {}
      local o = k + B
      -- von oben (placeDown): die Turtle selbst ist keine Decke
      local vonOben = boden or (art ~= "laterne" and wand)
      if erreichbar[o] and vonOben then
        stellen[#stellen + 1] = { k = o, art = "runter" }
      end
      if boden or wand or decke then
        for f = 0, 3 do
          local s = k - DK[f]
          if erreichbar[s] then stellen[#stellen + 1] = { k = s, art = "vorne", f = f } end
        end
      end
      if #stellen > 0 then liste[#liste + 1] = { k = k, stellen = stellen } end
    end
  end
  table.sort(liste, function(a, c) return a.k < c.k end)
  return liste
end

-- ================= Abdeckung =================
-- Fuer jeden Kandidaten: welche dunklen Stellen bekaemen mindestens das
-- Ziel-Licht? Abstand <= R = Lichtstaerke - Ziel, gezaehlt durch Zellen,
-- die Licht durchlassen. grenze (optional): nur Zellen in diesem Bereich.
function K.abdeckungen(welt, C, D, R, grenze)
  local idx = {}
  for i, k in ipairs(D) do idx[k] = i end
  local cov, covBy = {}, {}
  for i = 1, #D do covBy[i] = {} end
  local gesehen, gen = {}, 0
  for ci = 1, #C do
    gen = gen + 1
    local liste = {}
    local start = C[ci].k
    local front = { start }
    gesehen[start] = gen
    local d = 0
    local schritte = 0
    while true do
      for _, k in ipairs(front) do
        local si = idx[k]
        if si then liste[#liste + 1] = si end
      end
      if d >= R then break end
      local neu = {}
      for _, k in ipairs(front) do
        for j = 1, 6 do
          local m = k + N6[j]
          if gesehen[m] ~= gen then
            local id = welt[m]
            if id and KL[id].durch and (not grenze or K.imBereichK(grenze, m)) then
              gesehen[m] = gen
              neu[#neu + 1] = m
            end
          end
        end
      end
      schritte = schritte + #front
      if #neu == 0 then break end
      front = neu
      d = d + 1
    end
    cov[ci] = liste
    for _, si in ipairs(liste) do
      local t = covBy[si]
      t[#t + 1] = ci
    end
    K.atme(schritte + 10)
  end
  return cov, covBy
end

-- ================= Optimierung =================
-- Mengenueberdeckung: moeglichst wenige Kandidaten, so dass jede dunkle
-- Stelle (die ueberhaupt erreichbar ist) Licht bekommt.

local function zufall(seed)
  local s = math.floor(seed or 1) % 2147483647
  if s <= 0 then s = s + 2147483646 end
  return function(n)
    s = (s * 16807) % 2147483647
    return (s % n) + 1
  end
end
K.zufall = zufall

-- Max-Heap
local function heapNeu() return { n = 0, p = {}, v = {} } end
local function heapRein(h, prio, wert)
  local n = h.n + 1
  h.n = n
  local p, v = h.p, h.v
  p[n], v[n] = prio, wert
  while n > 1 do
    local e = math.floor(n / 2)
    if p[e] >= p[n] then break end
    p[e], p[n] = p[n], p[e]
    v[e], v[n] = v[n], v[e]
    n = e
  end
end
local function heapRaus(h)
  local p, v = h.p, h.v
  local prio, wert = p[1], v[1]
  local n = h.n
  p[1], v[1] = p[n], v[n]
  p[n], v[n] = nil, nil
  n = n - 1
  h.n = n
  local i = 1
  while true do
    local l, r = 2 * i, 2 * i + 1
    local m = i
    if l <= n and p[l] > p[m] then m = l end
    if r <= n and p[r] > p[m] then m = r end
    if m == i then break end
    p[i], p[m] = p[m], p[i]
    v[i], v[m] = v[m], v[i]
    i = m
  end
  return prio, wert
end

-- Gierig ergaenzen, bis nichts Abdeckbares mehr fehlt.
-- gedeckt[si] = Anzahl gewaehlter Kandidaten, die si decken (wird geaendert)
local function gierig(cov, covBy, gedeckt, wahl, drin, nurKandidaten)
  local function wert(ci)
    local g, sel = 0, 0
    for _, si in ipairs(cov[ci]) do
      if (gedeckt[si] or 0) == 0 then
        g = g + 1
        sel = sel + 1 / #covBy[si]
      end
    end
    if g == 0 then return 0 end
    return g + 0.5 * sel / (g + 1)
  end
  local h = heapNeu()
  local liste = nurKandidaten
  if not liste then
    liste = {}
    for ci = 1, #cov do liste[ci] = ci end
  end
  for _, ci in ipairs(liste) do
    if not drin[ci] then
      local w = wert(ci)
      if w > 0 then heapRein(h, w, ci) end
      K.atme(#cov[ci] + 1)
    end
  end
  while h.n > 0 do
    local _, ci = heapRaus(h)
    local w = wert(ci)
    if w > 0 then
      if h.n == 0 or w >= h.p[1] - 1e-9 then
        wahl[#wahl + 1] = ci
        drin[ci] = true
        for _, si in ipairs(cov[ci]) do gedeckt[si] = (gedeckt[si] or 0) + 1 end
      else
        heapRein(h, w, ci)
      end
    end
    K.atme(#cov[ci] + 1)
  end
  return wahl
end

local function zaehle(wahl, cov)
  local cnt = {}
  for _, ci in ipairs(wahl) do
    for _, si in ipairs(cov[ci]) do cnt[si] = (cnt[si] or 0) + 1 end
  end
  return cnt
end

-- Kandidaten weglassen, deren Stellen alle doppelt gedeckt sind
local function entferneUnnoetige(wahl, cov)
  local cnt = zaehle(wahl, cov)
  local ord = {}
  for i, ci in ipairs(wahl) do ord[i] = ci end
  table.sort(ord, function(a, b)
    if #cov[a] ~= #cov[b] then return #cov[a] < #cov[b] end
    return a < b
  end)
  local weg = {}
  for _, ci in ipairs(ord) do
    local noetig = false
    for _, si in ipairs(cov[ci]) do
      if cnt[si] < 2 then noetig = true; break end
    end
    if not noetig then
      weg[ci] = true
      for _, si in ipairs(cov[ci]) do cnt[si] = cnt[si] - 1 end
    end
  end
  local neu = {}
  for _, ci in ipairs(wahl) do
    if not weg[ci] then neu[#neu + 1] = ci end
  end
  return neu
end

-- Lokale Verbesserung: eine Fackel so verschieben, dass sie ihre
-- allein gedeckten Stellen behaelt und moeglichst viele einfach gedeckte
-- Stellen anderer mitnimmt; danach Ueberfluessiges weglassen.
local function verbessere(wahl, cov, covBy, rnd, runden)
  local best = {}
  for i, ci in ipairs(wahl) do best[i] = ci end
  local cur = best
  local marke, gen = {}, 0
  for _ = 1, runden do
    if #cur <= 1 then break end
    local cnt = zaehle(cur, cov)
    local drin = {}
    for _, ci in ipairs(cur) do drin[ci] = true end
    local ai = rnd(#cur)
    local a = cur[ai]
    gen = gen + 1
    local U, u0 = {}, nil
    for _, si in ipairs(cov[a]) do
      if cnt[si] == 1 then
        U[#U + 1] = si
        marke[si] = gen
        if not u0 or #covBy[si] < #covBy[u0] then u0 = si end
      end
    end
    local neu = nil
    if #U == 0 then
      neu = {}
      for _, ci in ipairs(cur) do
        if ci ~= a then neu[#neu + 1] = ci end
      end
    else
      local besteC, besteW, gleich = nil, -1, 0
      for _, c in ipairs(covBy[u0]) do
        if c ~= a and not drin[c] then
          local treffer, extra = 0, 0
          for _, si in ipairs(cov[c]) do
            if marke[si] == gen then treffer = treffer + 1
            elseif cnt[si] == 1 then extra = extra + 1 end
          end
          if treffer == #U then
            if extra > besteW then
              besteC, besteW, gleich = c, extra, 1
            elseif extra == besteW then
              gleich = gleich + 1
              if rnd(gleich) == 1 then besteC = c end
            end
          end
        end
        K.atme(#cov[c] + 1)
      end
      if besteC then
        neu = {}
        for _, ci in ipairs(cur) do neu[#neu + 1] = (ci == a) and besteC or ci end
        neu = entferneUnnoetige(neu, cov)
      end
    end
    if neu then
      cur = neu
      if #cur < #best then
        best = {}
        for i, ci in ipairs(cur) do best[i] = ci end
      end
    end
  end
  return best
end

-- Untergrenze: (a) Flaeche / groesste Abdeckung, (b) Stellen, die paarweise
-- keinen gemeinsamen Kandidaten haben (jede braucht ein eigenes Licht).
local function untergrenze(cov, covBy, abdeckbar)
  local maxCov = 0
  for ci = 1, #cov do
    if #cov[ci] > maxCov then maxCov = #cov[ci] end
  end
  local n = #abdeckbar
  if n == 0 or maxCov == 0 then return 0 end
  local a = math.ceil(n / maxCov)
  local ord = {}
  for i, si in ipairs(abdeckbar) do ord[i] = si end
  table.sort(ord, function(x, y)
    if #covBy[x] ~= #covBy[y] then return #covBy[x] < #covBy[y] end
    return x < y
  end)
  local benutzt, unabh = {}, 0
  for _, si in ipairs(ord) do
    local frei = true
    for _, ci in ipairs(covBy[si]) do
      if benutzt[ci] then frei = false; break end
    end
    if frei then
      unabh = unabh + 1
      for _, ci in ipairs(covBy[si]) do benutzt[ci] = true end
    end
  end
  return math.max(a, unabh)
end

-- Gitter-Saat fuer offene Flaechen: Rauten mit Radius R pflastern die
-- Ebene luekenlos (Gitter (R, R+1) und (-(R+1), R), je Raute 2R^2+2R+1
-- Zellen; bei R = 13 also 365). Je Verschiebung: Gitterpunkte auf den
-- besten Kandidaten der Spalte legen, Luecken gierig fuellen.
local function gitterLoesungen(D, C, cov, covBy, R, maxVersuche, nurKand)
  local spalte = {}
  for ci = 1, #C do
    if #cov[ci] > 0 then
      local x, _, z = K.koord(C[ci].k)
      local sk = (x + H) * B + (z + H)
      local alt = spalte[sk]
      if not alt or #cov[ci] > #cov[alt] then spalte[sk] = ci end
    end
  end
  local x1, x2, z1, z2 = math.huge, -math.huge, math.huge, -math.huge
  for _, k in ipairs(D) do
    local x, _, z = K.koord(k)
    if x < x1 then x1 = x end
    if x > x2 then x2 = x end
    if z < z1 then z1 = z end
    if z > z2 then z2 = z end
  end
  if x1 == math.huge then return nil end
  local N = 2 * R * R + 2 * R + 1
  local m = 2 * R + 1
  local function nahe(x, z)
    local beste, bw = nil, -1
    for d = 0, 2 do
      for dx = -d, d do
        local rest = d - math.abs(dx)
        for _, dz in ipairs(rest == 0 and { 0 } or { -rest, rest }) do
          local ci = spalte[(x + dx + H) * B + (z + dz + H)]
          if ci and #cov[ci] > bw then beste, bw = ci, #cov[ci] end
        end
      end
      if beste then return beste end
    end
    return nil
  end
  local versuche = math.min(maxVersuche, 2 * N)
  local best = nil
  for v = 0, versuche - 1 do
    local spiegel = (v % 2 == 1)
    local o = math.floor((v - (v % 2)) / 2 * (N / math.max(1, math.floor(versuche / 2)))) % N
    local wahl, drin = {}, {}
    for x = x1 - R, x2 + R do
      if not spiegel then
        local z0 = (o - m * x) % N
        local z = (z1 - R) + ((z0 - (z1 - R)) % N)
        while z <= z2 + R do
          local ci = nahe(x, z)
          if ci and not drin[ci] then wahl[#wahl + 1] = ci; drin[ci] = true end
          z = z + N
        end
      else
        -- gespiegeltes Gitter: x + m*z = o (mod N), Rollen von x und z getauscht
        for z = z1 - R, z2 + R do
          local xr = (o - m * z) % N
          if x % N == xr then
            local ci = nahe(x, z)
            if ci and not drin[ci] then wahl[#wahl + 1] = ci; drin[ci] = true end
          end
        end
      end
    end
    local gedeckt = zaehle(wahl, cov)
    -- nur Kandidaten, die eine offene Stelle decken
    local offen, kand, kdrin = 0, {}, {}
    for si = 1, #covBy do
      if (gedeckt[si] or 0) == 0 and #covBy[si] > 0 then
        offen = offen + 1
        for _, ci in ipairs(covBy[si]) do
          if not kdrin[ci] then kdrin[ci] = true; kand[#kand + 1] = ci end
        end
      end
    end
    if offen > 0 then gierig(cov, covBy, gedeckt, wahl, drin, kand) end
    wahl = entferneUnnoetige(wahl, cov)
    if not best or #wahl < #best then best = wahl end
    K.atme(500)
  end
  return best
end

-- Hauptfunktion. D = dunkle Stellen (Schluessel), C = Kandidaten,
-- cov/covBy aus K.abdeckungen, R = Reichweite.
-- Liefert Liste gewaehlter Kandidaten-Indizes und Kennzahlen.
function K.optimiere(D, C, cov, covBy, R, opt)
  opt = opt or {}
  local rnd = zufall(opt.seed or 12345)
  local abdeckbar, unabdeckbar = {}, {}
  for si = 1, #D do
    if #covBy[si] > 0 then abdeckbar[#abdeckbar + 1] = si else unabdeckbar[#unabdeckbar + 1] = si end
  end
  local info = { stellen = #D, abdeckbar = #abdeckbar, unabdeckbar = #unabdeckbar }
  if #abdeckbar == 0 then
    info.untergrenze, info.gierig, info.ergebnis = 0, 0, 0
    return {}, info, unabdeckbar
  end

  local wahl = gierig(cov, covBy, {}, {}, {})
  wahl = entferneUnnoetige(wahl, cov)
  info.gierig = #wahl
  local best = wahl

  if opt.gitter ~= false and R >= 2 then
    local g = gitterLoesungen(D, C, cov, covBy, R, opt.gitterVersuche or 48)
    if g then
      info.gitter = #g
      if #g < #best then best = g end
    end
  end

  local runden = opt.runden or math.min(600, 30 * #best + 30)
  best = verbessere(best, cov, covBy, rnd, runden)
  info.ergebnis = #best
  info.untergrenze = untergrenze(cov, covBy, abdeckbar)
  return best, info, unabdeckbar
end

-- Prueft, ob eine Auswahl alle abdeckbaren Stellen deckt (fuer Tests)
function K.deckt(wahl, cov, covBy)
  local cnt = zaehle(wahl, cov)
  local fehlt = 0
  for si = 1, #covBy do
    if #covBy[si] > 0 and (cnt[si] or 0) == 0 then fehlt = fehlt + 1 end
  end
  return fehlt == 0, fehlt
end

-- ================= Tour =================
-- Laenge einer Rundfahrt (naechster Nachbar) ueber die Standplaetze, zurueck
-- zum Start. Fuer die Sprit-Schaetzung.
function K.tourLaenge(welt, start, aufgaben, gesperrt, bereich)
  local offen = {}
  for i, a in ipairs(aufgaben) do offen[i] = a end
  local summe, hier = 0, start
  while #offen > 0 do
    local dist = K.wege(welt, hier, gesperrt, nil, bereich)
    local bi, bd, bk = nil, math.huge, nil
    for i, a in ipairs(offen) do
      for _, s in ipairs(a.stellen) do
        local d = dist[s.k]
        if d and d < bd then bi, bd, bk = i, d, s.k end
      end
    end
    if not bi then break end
    summe = summe + bd
    hier = bk
    table.remove(offen, bi)
  end
  local dist = K.wege(welt, hier, gesperrt, nil, bereich)
  summe = summe + (dist[start] or 0)
  return summe
end

-- ================= Dimension =================
-- Ziel-Blocklicht je Dimension (Werte aus DimensionTypes von 1.21.1)
function K.zielFuerDimension(dim)
  if dim == "minecraft:the_nether" then return 8, "nether" end
  if dim == "minecraft:overworld" or dim == "minecraft:the_end" then return 1, "normal" end
  return 1, "unbekannt"
end

-- ================= Karte speichern =================
function K.karteText(welt)
  local x1, y1, z1, x2, y2, z2
  local nummer, sigs = {}, {}
  for k, id in pairs(welt) do
    local x, y, z = K.koord(k)
    if not x1 then
      x1, y1, z1, x2, y2, z2 = x, y, z, x, y, z
    else
      if x < x1 then x1 = x elseif x > x2 then x2 = x end
      if y < y1 then y1 = y elseif y > y2 then y2 = y end
      if z < z1 then z1 = z elseif z > z2 then z2 = z end
    end
    if not nummer[id] then
      sigs[#sigs + 1] = KL[id].sig
      nummer[id] = #sigs
    end
  end
  if not x1 then return "FK1 leer\n" end
  local teile = {}
  local lauf, wert = 0, -1
  local n = 0
  for x = x1, x2 do
    for y = y1, y2 do
      local basis = K.schluessel(x, y, 0)
      for z = z1, z2 do
        local id = welt[basis + z]
        local w = id and nummer[id] or 0
        if w == wert then
          lauf = lauf + 1
        else
          if lauf > 0 then teile[#teile + 1] = lauf .. ":" .. wert end
          wert, lauf = w, 1
        end
      end
      n = n + (z2 - z1 + 1)
      if n > 20000 then K.atme(n); n = 0 end
    end
  end
  if lauf > 0 then teile[#teile + 1] = lauf .. ":" .. wert end
  return "FK1 " .. table.concat({ x1, y1, z1, x2, y2, z2 }, " ") .. "\n"
    .. table.concat(sigs, "\n") .. "\n=\n" .. table.concat(teile, ",") .. "\n"
end

function K.karteLesen(text)
  local welt = {}
  if type(text) ~= "string" then return nil end
  local kopf, rest = text:match("^FK1 ([^\n]*)\n(.*)$")
  if not kopf then return nil end
  if kopf == "leer" then return welt end
  local g = {}
  for zahl in kopf:gmatch("%-?%d+") do g[#g + 1] = tonumber(zahl) end
  if #g ~= 6 then return nil end
  local sigTeil, daten = rest:match("^(.-)\n=\n(.*)$")
  if not sigTeil then return nil end
  local ids = {}
  for zeile in sigTeil:gmatch("[^\n]+") do
    local id = K.klasseAusSig(zeile)
    if not id then return nil end
    ids[#ids + 1] = id
  end
  local x1, y1, z1, y2, z2 = g[1], g[2], g[3], g[5], g[6]
  local breite = z2 - z1 + 1
  local hoehe = y2 - y1 + 1
  local pos = 0
  local n = 0
  for lauf, w in daten:gmatch("(%d+):(%d+)") do
    lauf, w = tonumber(lauf), tonumber(w)
    local id = (w > 0) and ids[w] or nil
    if id then
      for i = pos, pos + lauf - 1 do
        local zi = i % breite
        local rest2 = (i - zi) / breite
        local yi = rest2 % hoehe
        local xi = (rest2 - yi) / hoehe
        welt[K.schluessel(x1 + xi, y1 + yi, z1 + zi)] = id
      end
    end
    pos = pos + lauf
    n = n + lauf
    if n > 20000 then K.atme(n); n = 0 end
  end
  return welt
end

return K
