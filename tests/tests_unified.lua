package.path = "./?.lua;" .. package.path
local H = require("harness")
local check = H.check

-- The unified export (VSU1 container): slice 1 of the R-37 build.
-- The registry is a shared global; clear it between blocks so
-- registrations never leak from one scenario into the next.
local function lines(s)
  local out = {}
  for l in (s .. "\n"):gmatch("(.-)\n") do out[#out + 1] = l end
  return out
end

-- Independent re-verification of a container, written from the
-- grammar (not from Unified.lua's code): END count + canonical
-- adler, and every envelope's len + adler.
local function verify(ns, s)
  local ls = lines(s)
  local count, adler = ls[#ls]:match("^END:(%d+):([0-9a-f]+)$")
  if not count then return false, "no END line" end
  if tonumber(count) ~= #ls - 2 then return false, "count " .. count .. " vs " .. (#ls - 2) end
  local stream = table.concat(ls, "\n", 1, #ls - 1) .. "\n"
  if ns.Adler32(stream) ~= adler then return false, "END adler" end
  for i = 2, #ls - 1 do
    local len, a, payload = ls[i]:match("^[A-Z][A-Z]%d+:(%d+):([0-9a-f]+):(.*)$")
    if not len then return false, "line " .. i .. " not an envelope" end
    if tonumber(len) ~= #payload then return false, "line " .. i .. " len" end
    if ns.Adler32(payload) ~= a then return false, "line " .. i .. " adler" end
  end
  return true
end

local function envelope(ns, tag, payload)
  return tag .. ":" .. #payload .. ":" .. ns.Adler32(payload) .. ":" .. payload
end

-- 1. Happy path: SB only, no suite addons registered.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local bare = ns.Export()
  local s = ns.ExportUnified()
  check("unified returns a string", type(s) == "string", s)
  local ls = lines(s)
  check("header is VSU1 with made + CharKey", ls[1] == "VSU1:1790000000:Tavlius-Emberfall", ls[1])
  check("SB payload is the bare string byte for byte",
    ls[2] == envelope(ns, "SB1", bare), ls[2])
  local ok, why = verify(ns, s)
  check("container verifies independently", ok, why)
  check("saved per character", VulcanSimBenchCharDB.lastUnified == s)
  local cf = ns.CopyFrame()
  check("copy box shown with the container", cf and cf.shown and cf.text == s)
  local notes = VulcanSimBenchCharDB.lastUnifiedNotes
  local joined = table.concat(notes, "\n")
  check("absent RunBook named", joined:find("RunBook not found", 1, true) ~= nil, joined)
  check("absent GrindWatch named", joined:find("GrindWatch not found", 1, true) ~= nil, joined)
  check("absent DuoQuest named", joined:find("DuoQuest not found", 1, true) ~= nil, joined)
  -- A sample container for the site's VSU cross-checks (tests/vsu.test.js).
  local fh = io.open("./sample_unified.txt", "w"); fh:write(s); fh:close()
end

-- 2. A provider joins: its finished line rides after SB, the
--    token map froze in the prepass (P0 exporter, P1 partner).
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local seenCtx
  local okReg = ns.RegisterSection(1, {
    tag = "RB", version = 1,
    identities = function(ctx) return { "Partner-Realm", "Tavlius-Emberfall" } end,
    section = function(ctx) seenCtx = ctx return envelope(ns, "RB1", "PAYLOAD") end,
  })
  check("registration accepted", okReg == true)
  local s, notes = ns.BuildUnified(ns.Collect())
  local ls = lines(s)
  check("provider line after SB", ls[3] == envelope(ns, "RB1", "PAYLOAD"), ls[3])
  local ok, why = verify(ns, s)
  check("two-section container verifies", ok, why)
  check("exporter token is P0", seenCtx.tokens["Tavlius-Emberfall"] == "P0")
  check("partner token is P1", seenCtx.tokens["Partner-Realm"] == "P1")
  check("TokenFor agrees", seenCtx.TokenFor("Partner-Realm") == "P1")
  local joined = table.concat(notes, "\n")
  check("present RunBook not named absent", not joined:find("RunBook not found", 1, true), joined)
end

-- 3. Provider isolation: one throws, one returns a bad envelope,
--    one returns nil; the good one still exports.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.RegisterSection(1, { tag = "RB", version = 1,
    section = function() return envelope(ns, "RB1", "GOOD") end })
  ns.RegisterSection(1, { tag = "GW", version = 1,
    section = function() error("boom") end })
  ns.RegisterSection(1, { tag = "DQ", version = 1,
    section = function() return "DQ1:4:00000000:NOPE" end })   -- adler wrong
  ns.RegisterSection(1, { tag = "ZZ", version = 1,
    section = function() return nil end })                     -- nothing to export
  local s, notes = ns.BuildUnified(ns.Collect())
  local ls = lines(s)
  check("good section present", ls[3] == envelope(ns, "RB1", "GOOD"), table.concat(ls, "|"))
  check("only SB + the good section", #ls == 4, #ls)   -- header, SB, RB, END
  local ok, why = verify(ns, s)
  check("container still verifies", ok, why)
  local joined = table.concat(notes, "\n")
  check("throwing provider named failed", joined:find("GrindWatch section failed", 1, true) ~= nil, joined)
  check("bad envelope named failed", joined:find("DuoQuest section failed", 1, true) ~= nil, joined)
  check("nil provider silent", not joined:find("ZZ", 1, true), joined)
end

-- 4. Registry rules: the contract lives on the shared global;
--    registrations coexist per spec, and the assembler selects
--    the highest spec it supports.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local dummy = function() return nil end
  -- The contract is published when SimBench loads: after boot the
  -- global stands with Register on it, before any SimBench call.
  check("contract published at load", type(_G.VulcanSuiteSections) == "table"
    and type(_G.VulcanSuiteSections.Register) == "function")
  check("SB registration refused",
    ns.RegisterSection(1, { tag = "SB", version = 1, section = dummy }) == false)
  check("lowercase tag refused",
    ns.RegisterSection(1, { tag = "rb", version = 1, section = dummy }) == false)
  check("spec 1 registers via ns",
    ns.RegisterSection(1, { tag = "DQ", version = 1, section = dummy }) == true)
  check("global now carries Register", type(_G.VulcanSuiteSections.Register) == "function")
  check("spec 2 registers via the global, coexisting",
    _G.VulcanSuiteSections.Register(2, { tag = "DQ", version = 1, section = dummy }) == true)
  check("spec-1 build still selects the spec-1 provider",
    ns.SectionProvider("DQ") ~= nil)
  check("a spec-2-only tag is unusable at spec 1",
    _G.VulcanSuiteSections.Register(2, { tag = "GW", version = 1, section = dummy }) == true
    and ns.SectionProvider("GW") == nil)
  local _, notes = ns.BuildUnified(ns.Collect())
  check("newer format named in notes",
    table.concat(notes, "\n"):find("newer suite format", 1, true) ~= nil, table.concat(notes, "\n"))
end

-- 8. A provider's refusal (nil, err) is named; a bare nil is not.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.RegisterSection(1, { tag = "RB", version = 1,
    section = function() return nil, "the run store is locked" end })
  ns.RegisterSection(1, { tag = "GW", version = 1,
    section = function() return nil end })
  local _, notes = ns.BuildUnified(ns.Collect())
  local joined = table.concat(notes, "\n")
  check("refusal named with its reason",
    joined:find("RunBook section failed: the run store is locked", 1, true) ~= nil, joined)
  check("bare nil stays silent", not joined:find("GrindWatch section failed", 1, true), joined)
end

-- 9. Writer-side envelope strictness: a provider line that would
--    not survive the reader is a failed section, never emitted.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local function reg(tag, line)
    ns.RegisterSection(1, { tag = tag, version = 1, section = function() return line end })
  end
  reg("RB", "RB1:04:" .. ns.Adler32("QUJD") .. ":QUJD")              -- leading-zero length
  reg("GW", "GW1:4:" .. ns.Adler32("QUJD") .. ":QUJD\n")             -- raw line ending
  reg("DQ", "DQ1:5:" .. ns.Adler32("QUJD ") .. ":QUJD ")             -- trailing space in payload
  ns.RegisterSection(1, { tag = "ZZ", version = 1, section = function()
    local p = "QUJ\200D"                                             -- non-ASCII payload byte
    return "ZZ1:" .. #p .. ":" .. ns.Adler32(p) .. ":" .. p
  end })
  ns.RegisterSection(1, { tag = "ZY", version = 1, section = function()
    local p = string.rep("A", 4 * 1024 * 1024 + 1)                 -- one byte over the section cap
    return "ZY1:" .. #p .. ":" .. ns.Adler32(p) .. ":" .. p
  end })
  ns.RegisterSection(1, { tag = "ZX", version = 1, section = function()
    local p = string.rep("A", 4 * 1024 * 1024)                     -- exactly at the cap: a valid line
    return "ZX1:" .. #p .. ":" .. ns.Adler32(p) .. ":" .. p
  end })
  local s, notes = ns.BuildUnified(ns.Collect())
  local ls = lines(s)
  check("only SB and the at-cap section survive strict verification", #ls == 4, tostring(#ls))
  check("the over-cap line is named failed",
    table.concat(notes, "\n"):find("ZY section failed", 1, true) ~= nil, table.concat(notes, "\n"))
  local joined = table.concat(notes, "\n")
  check("each bad line named failed",
    joined:find("RunBook section failed", 1, true) ~= nil
    and joined:find("GrindWatch section failed", 1, true) ~= nil
    and joined:find("DuoQuest section failed", 1, true) ~= nil, joined)
end

-- 5. Token order is frozen by sorting, not by declaration order:
--    two providers declaring in opposite orders agree.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  local maps = {}
  local function reg(tag, ids)
    ns.RegisterSection(1, { tag = tag, version = 1,
      identities = function() return ids end,
      section = function(ctx) maps[#maps + 1] = ctx.tokens return nil end })
  end
  reg("RB", { "Zed-Realm", "Anna-Realm" })
  reg("GW", { "Anna-Realm", "Mike-Realm" })
  ns.BuildUnified(ns.Collect())
  check("both providers saw a map", #maps == 2)
  check("maps identical across providers",
    maps[1]["Anna-Realm"] == maps[2]["Anna-Realm"] and maps[1]["Zed-Realm"] == maps[2]["Zed-Realm"])
  check("sorted assignment", maps[1]["Anna-Realm"] == "P1"
    and maps[1]["Mike-Realm"] == "P2" and maps[1]["Zed-Realm"] == "P3",
    maps[1]["Anna-Realm"] .. maps[1]["Mike-Realm"] .. maps[1]["Zed-Realm"])
end

-- 6. Slash path: /simx unified shows the container.
do
  _G.VulcanSuiteSections = nil
  local h = H.boot()
  local ns = h.ns
  ns.Slash("unified")
  local cf = ns.CopyFrame()
  check("slash unified shows a container", cf and cf.shown
    and type(cf.text) == "string" and cf.text:match("^VSU1:") ~= nil, cf and cf.text)
end

-- 7. Combat: the unified export refuses exactly like the bare one.
do
  _G.VulcanSuiteSections = nil
  local cl = H.defaultClient(); cl.lockdown = true
  local h = H.boot({ client = cl })
  check("combat refuses", h.ns.ExportUnified() == nil)
end

H.finish("SimBench unified")
