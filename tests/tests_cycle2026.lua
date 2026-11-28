-- Enhancement Cycle 2026-11-28 (SimBench): guards for the cycle's
-- fixes. Each block names the finding it pins (A = Astra leg,
-- N = Neon leg, Q = Quill's own critiques; see the cycle record).
package.path = "./?.lua;" .. package.path
local H = require("harness")
local check = H.check

local function lines(s)
  local out = {}
  for l in (s .. "\n"):gmatch("(.-)\n") do out[#out + 1] = l end
  return out
end
local function envelope(ns, tag, payload)
  return tag .. ":" .. #payload .. ":" .. ns.Adler32(payload) .. ":" .. payload
end

-- A1: names-off must hold in the container HEADER too, not only in
-- provider sections: no Name-Realm anywhere when names are off.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  _G.VulcanSimBenchDB = { unified = { names = false } }
  local s = ns.BuildUnified(ns.Collect())
  local ls = lines(s)
  check("A1 names-off: header carries the P0 token, not the identity",
    ls[1] == "VSU1:1790000000:P0", ls[1])
  check("A1 names-off: identity nowhere in the container",
    not s:find("Tavlius", 1, true), ls[1])
  _G.VulcanSimBenchDB = {}
  local s2 = ns.BuildUnified(ns.Collect())
  check("A1 names-on: header carries the identity as before",
    lines(s2)[1] == "VSU1:1790000000:Tavlius-Emberfall", lines(s2)[1])
end

-- N1: the exporter identity must not depend on Persist.lua (a
-- removable workaround): with ns.Persist gone, P0 still resolves.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.Persist = nil
  local s, _, ctx = ns.BuildUnified(ns.Collect())
  check("N1: exporter identity survives Persist retirement",
    ctx.exporter == "Tavlius-Emberfall" and ctx.tokens["Tavlius-Emberfall"] == "P0",
    tostring(ctx.exporter))
  check("N1: header still names the exporter", lines(s)[1] == "VSU1:1790000000:Tavlius-Emberfall", lines(s)[1])
end

-- Q6: a fractional provider version can never verify against its
-- own envelope; registration must refuse it up front.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local dummy = function() return nil end
  check("Q6: version 1.5 refused", ns.RegisterSection(1, { tag = "RB", version = 1.5, section = dummy }) == false)
  check("Q6: version 0 refused", ns.RegisterSection(1, { tag = "RB", version = 0, section = dummy }) == false)
  check("Q6: version 2 accepted", ns.RegisterSection(1, { tag = "RB", version = 2, section = dummy }) == true)
end

-- Q1: an error while building the SB section must surface like
-- ns.Export's failures (nil + lastError), never escape as a throw.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.Encode = function() error("encode boom") end
  local ok, res = pcall(ns.ExportUnified)
  check("Q1: ExportUnified does not throw on a build failure", ok and res == nil, tostring(res))
  check("Q1: the failure is kept for /simx debug",
    ns.lastError and ns.lastError:find("encode boom", 1, true) ~= nil, tostring(ns.lastError))
end

-- Q8: namespace seeds are unique per export, even in one second.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local data = ns.Collect()
  local _, _, c1 = ns.BuildUnified(data)
  local _, _, c2 = ns.BuildUnified(data)
  check("Q8: namespace seeds differ across exports", c1.namespace ~= c2.namespace,
    tostring(c1.namespace) .. " vs " .. tostring(c2.namespace))
end

-- Q3: the saved unified copy is capped; an oversize container is
-- still shown, just not kept in the per-character saved file.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local big = string.rep("A", 2 * 1024 * 1024 + 16)
  ns.RegisterSection(1, { tag = "ZZ", version = 1,
    section = function() return envelope(ns, "ZZ1", big) end })
  local s = ns.ExportUnified()
  check("Q3: oversize container still exports", type(s) == "string" and #s > #big)
  check("Q3: oversize container is not kept as the saved copy",
    VulcanSimBenchCharDB.lastUnified == nil, tostring(VulcanSimBenchCharDB.lastUnified))
  local joined = table.concat(VulcanSimBenchCharDB.lastUnifiedNotes or {}, "\n")
  check("Q3: the cap is said in the notes", joined:find("too large to keep", 1, true) ~= nil, joined)
end

-- A4: a declared trait tree whose node list cannot be read must
-- flag the export incomplete, not pass as a clean partial.
do
  local t = { config = 7, trees = {
    [1] = { { 11, 19552, 5, 5 } },
    [2] = { { 21, 24293, 1, 5 } } } }
  local h = H.boot({ traits = t })
  local ns = h.ns
  local orig = _G.C_Traits.GetTreeNodes
  _G.C_Traits.GetTreeNodes = function(tree) if tree == 2 then return nil end return orig(tree) end
  local F = ns.Decode(ns.Export())
  check("A4: unreadable tree flags talents missing",
    F.miss and F.miss:find("talents", 1, true) ~= nil, tostring(F.miss))
  check("A4: the readable tree still exports", F.ts == "19552:5", tostring(F.ts))
end

-- N4: two nodes for one spell at DIFFERENT ranks have no honest
-- single rank: the spell is left out (and flagged), not maxed.
do
  local t = { config = 7, trees = { [1] = {
    { 11, 19552, 3, 5 }, { 12, 19552, 5, 5 }, { 13, 24293, 1, 5 } } } }
  local h = H.boot({ traits = t })
  local F = h.ns.Decode(h.ns.Export())
  check("N4: disputed spell is not exported at an invented rank",
    F.ts == "24293:1", tostring(F.ts))
  check("N4: the dispute is flagged", F.miss and F.miss:find("talents", 1, true) ~= nil, tostring(F.miss))
end

-- Q2: with trait talents read-but-incomplete, the warning must not
-- claim the client has no talent functions.
do
  local t = { config = 7, trees = { [1] = {
    { 11, 19552, 3, 5 }, { 12, 19552, 5, 5 } } } }
  local h = H.boot({ traits = t })
  local data = h.ns.Collect()
  local w = table.concat(h.ns.Warnings(data), "\n")
  check("Q2: partial trait read warns as partial, not as no-API",
    w:find("Couldn't read all your talents", 1, true) ~= nil
    and w:find("no talent functions", 1, true) == nil, w)
end

-- A2: a stat value that is present but secret is dropped from the
-- totals; the slot must be named unread, not pass as complete.
do
  local c = H.defaultClient()
  c.items[1].stats = { ITEM_MOD_AGILITY_SHORT = H.SECRET, ITEM_MOD_STAMINA_SHORT = 15 }
  local h = H.boot({ client = c })
  local F = h.ns.Decode(h.ns.Export())
  check("A2: secret stat value flags the slot unread",
    F.miss and F.miss:find("itemstats1", 1, true) ~= nil, tostring(F.miss))
  check("A2: the readable stat still totals", F.is and F.is:find("STA:15", 1, true) ~= nil, tostring(F.is))
end

-- A5: no stats + no readable tooltip is NOT evidence of a statless
-- item: the slot stays unread instead of passing as empty success.
do
  local c = H.defaultClient()
  c.items[3] = { link = "|Hitem:99999:0|h[Mystery Spaulders]|h", stats = nil, tip = nil }
  local h = H.boot({ client = c })
  local F = h.ns.Decode(h.ns.Export())
  check("A5: statless-looking item with no tooltip flags unread",
    F.miss and F.miss:find("itemstats3", 1, true) ~= nil, tostring(F.miss))
end

-- A3: a secret buff component must not be silently zeroed into a
-- derived base stat, nor into a buffed AP total.
do
  local h = H.boot()
  local ns = h.ns
  local origStat = _G.UnitStat
  _G.UnitStat = function(_, i) if i == 1 then return 55, 200, H.SECRET, 0 end return origStat(_, i) end
  local origAP = _G.UnitAttackPower
  _G.UnitAttackPower = function() return 600, H.SECRET, 0 end
  local data = ns.Collect()
  local F = ns.Fields(data)
  local bs = H.kv(F.bs)
  check("A3: base strength omitted when its buff is unreadable", bs.str == nil, tostring(F.bs))
  check("A3: the omission is marked", (function()
    for _, k in ipairs(data.missing) do if k == "sheet.str.base" then return true end end return false end)(),
    table.concat(data.missing, ","))
  check("A3: buffed AP omitted when its buff is unreadable", H.kv(F.sh).ap == nil, tostring(F.sh))
  check("A3: base AP (read directly) is kept", H.kv(F.bs).ap == "600", tostring(F.bs))
end

-- N5: a weapon whose speed is a whole number still parses.
do
  local c = H.defaultClient()
  c.items[16].tip[3] = { left = "153 - 256 Damage", right = "Speed 3" }
  local h = H.boot({ client = c })
  local F = h.ns.Decode(h.ns.Export())
  check("N5: integer weapon speed exports", F.w and F.w:find("16:153:256:3", 1, true) ~= nil, tostring(F.w))
  check("N5: no weapon-missing flag for it",
    not (F.miss and F.miss:find("weapon16", 1, true)), tostring(F.miss))
end

-- Closing round 2 (Neon closing leg): a provider whose identities
-- declaration is not a list has broken the contract: its section
-- fails, named, instead of riding on an undeclared token map.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.RegisterSection(1, { tag = "RB", version = 1,
    identities = function() return "not-a-list" end,
    section = function() return envelope(ns, "RB1", "PAYLOAD") end })
  local s, notes = ns.BuildUnified(ns.Collect())
  check("R2: non-list identities fail the section, named",
    table.concat(notes, "\n"):find("RunBook section failed", 1, true) ~= nil, table.concat(notes, "\n"))
  check("R2: the failed section does not ride", #lines(s) == 3, tostring(#lines(s)))
end

-- Closing round 2: a time() that returns nil at logout must not
-- erase the character's saved-data marker.
do
  local h = H.boot({ saved = {}, marker = { chars = { ["Tavlius-Emberfall"] = 123 } } })
  _G.time = function() return nil end
  local out = h.logout()
  check("R2: a nil time() leaves the marker standing",
    out.marker and out.marker.chars and out.marker.chars["Tavlius-Emberfall"] == 123,
    out.marker and out.marker.chars and tostring(out.marker.chars["Tavlius-Emberfall"]))
end

-- Closing round 2: a damage range with nothing after it still
-- parses through the generic fallback.
do
  local h = H.boot()
  local w = h.ns.ParseWeapon({ { left = "5 - 10", right = "Speed 2.5" } })
  check("R2: a bare damage range parses", w and w.min == 5 and w.max == 10 and w.speed == 2.5,
    w and (tostring(w.min) .. "-" .. tostring(w.max)))
end

H.finish("SimBench cycle 2026-11-28")
