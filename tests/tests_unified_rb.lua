package.path = "./?.lua;" .. package.path
local H = require("harness")
local check = H.check

-- The real RunBook RB provider, driven through SimBench's real
-- assembler (ns.BuildUnified): the cross-addon conformance the
-- R-37 brief names. The invariants under test:
--   * ONE export-wide token map: a second provider (ZZ) declares
--     an identity that sorts before RunBook's partner, so under a
--     shared map the partner's token shifts; under a per-provider
--     map it would not. The same identity carries the same token
--     in both providers' emitted sections.
--   * Registration order changes nothing: the SAME provider set
--     registers in both orders, in both naming modes, and the
--     emitted records are identical.
-- RunBook's tree is a sibling checkout. With RB_DIR set, a
-- missing sibling is a failure; unset, the file says so loudly
-- and passes (a lone SimBench checkout cannot run it).
local RB_DIR = os.getenv("RB_DIR") or "../VulcanRunBook/"
local probe = io.open(RB_DIR .. "Unified.lua", "r")
if not probe then
  if os.getenv("RB_DIR") then
    check("RunBook sibling present at RB_DIR", false, RB_DIR)
    H.finish("SimBench unified RB (cross-addon)")
    return
  end
  print("tests_unified_rb: no RunBook sibling checkout at " .. RB_DIR .. " -- SKIPPED (set RB_DIR to enforce)")
  H.finish("SimBench unified RB (cross-addon)")
  return
end
probe:close()

local function loadRB(rbNS, file)
  local chunk = assert(loadfile(RB_DIR .. file))
  return chunk("VulcanRunBook", rbNS)
end

local function makeRB()
  local rbNS = { DB = { history = {}, old = {}, deleted = {} } }
  rbNS.On = function() end   -- Persist.lua registers hooks at load
  rbNS.Listen = function() end
  loadRB(rbNS, "Libs/LibDeflate/LibDeflate.lua")   -- sets rbNS.LibDeflate
  loadRB(rbNS, "Persist.lua")                       -- sets rbNS.Persist
  rbNS.VERSION = "1.1.0"
  rbNS.CharKey = function() return "Tavlius-Emberfall" end
  rbNS.RunUID = function(run)
    return tostring(run.serverStart or run.startedAt or 0) .. ":" .. tostring(run.char or "")
      .. ":" .. tostring(run.name or "")
  end
  rbNS.Gone = function(run) return rbNS.DB.deleted[rbNS.RunUID(run)] ~= nil end
  rbNS.DeathCount = function(run) return run.nd or 0 end
  rbNS.WipeCount = function(run) return run.nw or 0 end
  rbNS.DB.history = { {
    name = "Deadmines", mapID = 36, wing = "DM", diff = "N", diffName = "Normal",
    kind = "dungeon", char = "Tavlius-Emberfall",
    serverStart = 1790000100, serverEnd = 1790001900, elapsed = 1800, endReason = "cleared",
    bosses = { { id = 644, name = "Rhahk'Zor", t = 300, v = 1 } },
    members = { "Tavlius", "Mirel" },
    partners = { ["Mirel-Emberfall"] = { coin = 100, loot = 200 } },
    drops = { { id = 1001, t = 350 } },
    coin = 500, xp = 1200, nd = 2, nw = 1,
  } }
  rbNS.DB.old = { {
    lite = true, name = "The Stockade", mapID = 34, wing = "STK", diff = "N",
    diffName = "Normal", kind = "dungeon", char = "Tavlius-Emberfall",
    serverStart = 1790030000, serverEnd = 1790031500, elapsed = 1500, endReason = "cleared",
    bosses = { { id = 1, name = "Boss", t = 800 } }, coin = 50, xp = 300, nd = 0, nw = 0,
  } }
  loadRB(rbNS, "Unified.lua")   -- registers RB with the shared registry
  return rbNS
end

-- ZZ: a second provider sharing one identity with RB (Mirel)
-- and declaring one that sorts first (Aardvark). Its section
-- payload is the two identities as the export context renders
-- them, so the test reads cross-section tokens off the wire.
local function registerZZ(ns)
  return ns.RegisterSection(1, { tag = "ZZ", version = 1,
    identities = function() return { "Aardvark-ZZRealm", "Mirel-Emberfall" } end,
    section = function(ctx)
      -- The provider idiom: literal identity when names are
      -- on, the shared token when they are off (as RB renders).
      local render = function(id) return ctx.names and id or ctx.TokenFor(id) end
      local payload = "zz:" .. tostring(render("Mirel-Emberfall"))
        .. ":" .. tostring(render("Aardvark-ZZRealm"))
      return "ZZ1:" .. #payload .. ":" .. ns.Adler32(payload) .. ":" .. payload
    end })
end

local function sectionPayload(container, tag)
  for l in (container .. "\n"):gmatch("(.-)\n") do
    local payload = l:match("^" .. tag .. ":%d+:[0-9a-f]+:(.+)$")
    if payload then return payload end
  end
  return nil
end

local function rbRecord(rbNS, container)
  local payload = sectionPayload(container, "RB1")
  if not payload then return nil end
  local packed = rbNS.Persist.Base64Decode(payload)
  local ok, raw = pcall(rbNS.LibDeflate.DecompressDeflate, rbNS.LibDeflate, packed)
  assert(ok and raw, "RB payload inflates")
  return rbNS.Persist.Deserialize(raw)
end

-- One scenario: registration order x naming mode. Returns the
-- decoded RB record (made zeroed) and the ZZ payload.
local function scenario(rbFirst, namesOff)
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  -- The boot installs the saved-variables defaults; the toggle
  -- is set after it, as the game would present it at export time.
  if namesOff then _G.VulcanSimBenchDB = { unified = { names = false } } end
  local rbNS
  if rbFirst then rbNS = makeRB(); check("ZZ registers", registerZZ(ns))
  else check("ZZ registers", registerZZ(ns)); rbNS = makeRB() end
  local container = ns.BuildUnified(ns.Collect())
  local rec = rbRecord(rbNS, container)
  if rec then rec.made = 0 end
  return rec, sectionPayload(container, "ZZ1"), rbNS
end

-- Names on, both orders: identical records; literal identities.
-- Cross-order equality is COMPLETE-record equality: the
-- canonical serializer sorts keys, so equal serializations are
-- deep-equal records (made is zeroed by the scenario).
local recA, zzA, rbOnA = scenario(true, false)
local recB, zzB, rbOnB = scenario(false, false)
check("names-on: RB section present in both orders", recA ~= nil and recB ~= nil)
check("names-on: complete RB records identical across registration orders",
  recA ~= nil and recB ~= nil
  and rbOnA.Persist.Serialize(recA) == rbOnB.Persist.Serialize(recB))
check("names-on: partner named literally", recA and recA.runs[1].partners[1].who == "Mirel-Emberfall")
check("names-on: ZZ payload carries literal identities in both orders",
  zzA == "zz:Mirel-Emberfall:Aardvark-ZZRealm" and zzB == zzA, zzA .. " / " .. tostring(zzB))
check("names-on: lite run keeps endReason through the real pipeline",
  recA and recA.runs[2].lite == true and recA.runs[2].endReason == "cleared")

-- Names off, both orders: the shared allocation is visible --
-- exporter P0, then sorted identities: Aardvark P1, Mirel P2.
-- A per-provider map would give Mirel P1 inside RB.
local offA, zzOffA, rbA = scenario(true, true)
local offB, zzOffB, rbOffB = scenario(false, true)
check("names-off: RB present in both orders", offA ~= nil and offB ~= nil)
check("names-off: Mirel's token inside RB is the export-wide P2 (not a per-provider P1)",
  offA and offA.runs[1].partners[1].who == "P2", offA and offA.runs[1].partners[1].who)
check("names-off: the same identity carries the same token in ZZ's section",
  zzOffA == "zz:P2:P1", zzOffA)
check("names-off: member list and partner slot agree inside RB",
  offA and offA.runs[1].members[2] == offA.runs[1].partners[1].who)
check("names-off: uid char segment is the exporter's token",
  offA and offA.runs[1].uid == "1790000100:P0:Deadmines", offA and offA.runs[1].uid)
check("names-off: complete RB records identical across registration orders",
  offA ~= nil and offB ~= nil
  and rbA.Persist.Serialize(offA) == rbOffB.Persist.Serialize(offB)
  and zzOffB == zzOffA)
check("names-off: no fixture name anywhere in the RB record", (function()
  if not offA then return false end
  local blob = rbA.Persist.Serialize(offA)
  return blob:find("Mirel", 1, true) == nil and blob:find("Tavlius", 1, true) == nil
    and blob:find("Emberfall", 1, true) == nil
end)())

H.finish("SimBench unified RB (cross-addon)")
