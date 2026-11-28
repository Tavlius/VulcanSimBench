-- SimBench: the unified suite export (the VSU1 container).
--
--   VSU1:<made epoch>:<Name-Realm>
--   SB1:<len>:<adler32>:<the FSX1 string, verbatim>
--   RB1:<len>:<adler32>:<base64 of deflated serialized section>
--   ...
--   END:<section count>:<adler32 over the canonical stream>
--
-- The design of record is the R-37 brief (VulcanSim repo,
-- docs/refresh-2026-11-26/simbench-unified-export-design.md).
-- The SB section is today's string byte for byte; the container
-- is a new artifact around it. Suite addons register section
-- providers in one shared global; SimBench assembles. Providers
-- return FINISHED section lines — SimBench only concatenates.
local _, ns = ...

-- The suite spec version this SimBench speaks. A provider
-- registered under a higher spec is left out (named in the
-- notes), never called under rules it was not written for.
local SPEC = 1

-- Known suite sections, for naming absences in the export notes.
local KNOWN = { RB = "RunBook", GW = "GrindWatch", DQ = "DuoQuest" }
local KNOWN_ORDER = { "RB", "GW", "DQ" }

---------------------------------------------------------------------------
-- The shared registry. One global table every suite addon can
-- reach (all addons share one Lua environment). Registration
-- under a spec version never replaces a NEWER registration of
-- the same tag; an equal-spec registration replaces (an addon
-- reloading re-registers itself).
---------------------------------------------------------------------------
local REG_KEY = "VulcanSuiteSections"

local function Registry()
  local r = _G[REG_KEY]
  if type(r) ~= "table" then r = {}; _G[REG_KEY] = r end
  if type(r.providers) ~= "table" then r.providers = {} end
  -- The registration contract lives on the global itself, so any
  -- suite addon can register without reaching into SimBench:
  --   VulcanSuiteSections.Register(spec, provider) -> true/false
  -- Registrations coexist per spec version (providers[tag][spec]);
  -- a registration never replaces one under a different spec, and
  -- the assembler selects the highest spec it supports.
  if type(r.Register) ~= "function" then
    r.Register = function(spec, provider)
      -- (A positive finite integer: math.huge passes a floor check, so
      -- finiteness is stated outright — the DuoQuest cycle's IsPosInt form.)
      if type(spec) ~= "number" or spec < 1 or spec ~= math.floor(spec) or spec >= math.huge then return false end
      if type(provider) ~= "table" then return false end
      local tag = provider.tag
      if type(tag) ~= "string" or not tag:match("^[A-Z][A-Z]$") then return false end
      if tag == "SB" then return false end   -- SB is SimBench's own section
      if type(provider.version) ~= "number" or provider.version < 1
        or provider.version ~= math.floor(provider.version) or provider.version >= math.huge then return false end
      if type(provider.section) ~= "function" then return false end
      local bySpec = r.providers[tag]
      if type(bySpec) ~= "table" then bySpec = {}; r.providers[tag] = bySpec end
      bySpec[spec] = provider
      return true
    end
  end
  return r
end

-- provider = { tag = "RB", version = 1,
--              identities = function(ctx) -> { "Name-Realm", ... } end,
--              section    = function(ctx) -> finishedLine | nil, err end }
-- SimBench's own handle on the shared contract.
function ns.RegisterSection(spec, provider)
  return Registry().Register(spec, provider)
end

-- Publish the contract as this file loads: an addon loading
-- after SimBench finds VulcanSuiteSections.Register standing,
-- without waiting for a SimBench call to create it.
Registry()

-- The provider a build at this spec uses for a tag: the highest
-- registered spec at or under SPEC, or nil (plus the spec found,
-- when every registration is newer than this build).
function ns.SectionProvider(tag)
  local bySpec = Registry().providers[tag]
  if type(bySpec) ~= "table" then return nil end
  local best, bestSpec, anySpec = nil, 0, nil
  for spec, provider in pairs(bySpec) do
    if type(spec) == "number" then
      if not anySpec or spec < anySpec then anySpec = spec end
      if spec <= SPEC and spec > bestSpec then best, bestSpec = provider, spec end
    end
  end
  return best, anySpec
end

---------------------------------------------------------------------------
-- The export context: the inclusion toggles plus the name-token
-- map, shared by every provider in one export. The map is built
-- in a prepass over ALL providers' declared identities and then
-- FROZEN — resolution is export-wide, never decided by whichever
-- provider happens to run first. P0 is always the exporter.
---------------------------------------------------------------------------
local function NewContext()
  VulcanSimBenchDB = VulcanSimBenchDB or {}
  local saved = VulcanSimBenchDB.unified
  local ctx = {
    spec = SPEC,
    names = not (type(saved) == "table" and saved.names == false),
    notes = not (type(saved) == "table" and saved.notes == false),
    tokens = {},       -- identity -> token ("P0", "P1", ...)
    exporter = nil,    -- this character's Name-Realm
    namespace = nil,   -- names-off imports: this export's namespace seed
  }
  function ctx.TokenFor(identity) return ctx.tokens[identity] end
  return ctx
end

local function FreezeTokens(ctx, declared)
  local me = ctx.exporter
  local seen, others = {}, {}
  for _, id in ipairs(declared) do
    if type(id) == "string" and id ~= me and not seen[id] then
      seen[id] = true
      others[#others + 1] = id
    end
  end
  table.sort(others)
  local tokens = {}
  if me then tokens[me] = "P0" end
  for i, id in ipairs(others) do tokens[id] = "P" .. i end
  ctx.tokens = tokens
end

---------------------------------------------------------------------------
-- Envelope helpers. <adler> is 8 lowercase hex digits (the FSX
-- family's own form); <len> and the version are canonical
-- decimals. A provider's finished line is checked against its
-- envelope before it enters the container: a line that does not
-- verify is a failed section, named — it never rides along.
---------------------------------------------------------------------------
local function Envelope(tag, version, payload)
  return tag .. version .. ":" .. #payload .. ":" .. ns.Adler32(payload) .. ":" .. payload
end

local function VerifyEnvelope(line, wantTag, wantVer)
  if type(line) ~= "string" then return false end
  -- A payload carrying a line ending, or trailing spaces/tabs,
  -- would not survive the reader's line splitting and stripping
  -- as the same bytes, so it is not a finished line at all.
  if line:find("[\r\n]") then return false end
  if #line > 4 * 1024 * 1024 + 64 then return false end   -- the reader's per-section encoded cap, with envelope room
  local tag, ver, len, adler, payload =
    line:match("^([A-Z][A-Z])(%d+):(%d+):([0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f][0-9a-f]):(.*)$")
  if not tag or tag ~= wantTag then return false end
  if ver ~= tostring(wantVer) then return false end   -- not the version it registered
  if tostring(tonumber(len)) ~= len then return false end   -- canonical decimal only
  if tonumber(len) ~= #payload then return false end
  if payload:find("[ \t]$") then return false end
  if payload:find("[\128-\255]") then return false end   -- provider payloads are base64: ASCII by
  -- construction, and the reader refuses anything else in them. (The SB
  -- section is not checked here: it is the FSX1 string verbatim, which
  -- can carry UTF-8 in localized tree names, exactly as a bare export can.)
  if #payload > 4 * 1024 * 1024 then return false end   -- the reader's per-section encoded cap, on the payload itself
  if ns.Adler32(payload) ~= adler then return false end
  return true
end

local function Now()
  if type(time) == "function" then
    local ok, t = pcall(time)
    if ok and type(t) == "number" then return math.floor(t) end
  end
  return 0
end

---------------------------------------------------------------------------
-- Assembly. Returns the container string and the export notes.
-- data is ns.Collect's result (the same data ns.Encode reads).
---------------------------------------------------------------------------
-- This character's Name-Realm, read directly (not via Persist.lua:
-- that module is a removable workaround for the client saved-data
-- bug, and the assembler must not lose the exporter identity --
-- and with it the P0 token -- the day it is retired).
local function CharKey()
  if ns.Persist and ns.Persist.CharKey then return ns.Persist.CharKey() end
  local name = ns.str(ns.try(UnitName, "player"))
  local realm = ns.str(ns.try(GetNormalizedRealmName))
  if not name or name == "" or not realm or realm == "" then return nil end
  return name .. "-" .. realm
end

function ns.BuildUnified(data)
  local notes = {}
  local ctx = NewContext()
  ctx.exporter = CharKey()
  local made = Now()
  ctx.made = made
  -- The namespace seed carries a per-session sequence as well as
  -- the epoch: two exports in the same second (or on a client
  -- whose time() fails, leaving made = 0) must not share a seed,
  -- or names-off imports from the two exports would collide.
  ns._unifiedSeq = (ns._unifiedSeq or 0) + 1
  ctx.namespace = "u" .. made .. "-" .. ns._unifiedSeq

  local reg = Registry()
  local tags = {}
  for tag in pairs(reg.providers) do tags[#tags + 1] = tag end
  table.sort(tags)

  -- Prepass: every usable provider declares its identities
  -- first; a provider that throws here has failed its section.
  local failed, usable = {}, {}
  local declared = {}
  for _, tag in ipairs(tags) do
    local provider, anySpec = ns.SectionProvider(tag)
    if not provider then
      if anySpec then
        notes[#notes + 1] = (KNOWN[tag] or tag) ..
          " writes a newer suite format than this SimBench reads; update SimBench to include its section."
      end
    elseif provider.identities then
      local ok, ids = pcall(provider.identities, ctx)
      if ok and type(ids) == "table" then
        usable[tag] = provider
        for _, id in ipairs(ids) do declared[#declared + 1] = id end
      elseif ok and ids == nil then
        usable[tag] = provider   -- declared nothing: still usable
      elseif ok then
        -- A non-table, non-nil return breaks the contract; calling
        -- the section anyway would freeze a token map built on a
        -- declaration nobody made. The section fails, named.
        failed[tag] = true
        notes[#notes + 1] = (KNOWN[tag] or tag) .. " section failed: its identities declaration was not a list."
      else
        failed[tag] = true
        notes[#notes + 1] = (KNOWN[tag] or tag) .. " section failed: " .. tostring(ids)
      end
    else
      usable[tag] = provider
    end
  end
  FreezeTokens(ctx, declared)

  -- Sections. SB first, always; providers in tag order. Each
  -- call is error-isolated: one addon's failure names its
  -- section and the rest still export.
  local lines = {}
  lines[#lines + 1] = Envelope("SB", 1, ns.Encode(data))
  for _, tag in ipairs(tags) do
    local provider = usable[tag]
    if provider and not failed[tag] then
      local ok, line, err = pcall(provider.section, ctx)
      if ok and line == nil and err ~= nil then
        notes[#notes + 1] = (KNOWN[tag] or tag) .. " section failed: " .. tostring(err)
      elseif ok and type(line) == "string" and line ~= "" then
        if VerifyEnvelope(line, tag, provider.version) then
          lines[#lines + 1] = line
        else
          notes[#notes + 1] = (KNOWN[tag] or tag) ..
            " section failed: its line did not verify against its own envelope."
        end
      elseif ok and line == nil then
        -- A present addon with nothing to export (and no refusal
        -- to report): no section, no note. Absence is a normal
        -- state, not a failure.
      elseif ok then
        notes[#notes + 1] = (KNOWN[tag] or tag) .. " section failed: it returned no line."
      else
        notes[#notes + 1] = (KNOWN[tag] or tag) .. " section failed: " .. tostring(line)
      end
    end
  end

  -- Absences the user can act on: a known suite addon that
  -- registered nothing was not installed, or not loaded yet.
  for _, tag in ipairs(KNOWN_ORDER) do
    if not reg.providers[tag] then
      notes[#notes + 1] = KNOWN[tag] ..
        " not found — its section is absent. Install it (and load it once) to include it."
    end
  end

  -- The canonical stream: every line above END, trailing
  -- whitespace stripped (our lines carry none), one LF each.
  -- Names off means the exporter's identity appears nowhere in
  -- the container, the header included: the header carries the
  -- exporter's token (P0) instead of the Name-Realm. (With no
  -- readable identity at all the header says "Unknown", as before.)
  local headID = ctx.exporter or "Unknown"
  if not ctx.names and ctx.exporter then headID = "P0" end
  local head = "VSU1:" .. made .. ":" .. headID
  local parts = { head }
  for _, l in ipairs(lines) do parts[#parts + 1] = l end
  local stream = table.concat(parts, "\n") .. "\n"
  local container = stream .. "END:" .. #lines .. ":" .. ns.Adler32(stream)
  return container, notes, ctx
end

-- Builds the unified export and opens the copy box, mirroring
-- ns.Export's flow and its combat/error behavior.
function ns.ExportUnified()
  local ok, data = pcall(ns.Collect)
  if not ok then
    ns.lastError = tostring(data)
    ns.Print("Export failed: " .. ns.lastError .. ". Type /simx debug, Ctrl+C, and attach it to a bug report on the add-on's issues page.")
    return nil
  end
  if not data then
    ns.Print("Can't export during combat: the game hides stats from addons until the fight ends. Try again after.")
    return nil
  end
  -- Assembly is error-isolated per provider, but building the SB
  -- section itself (ns.Encode) is not: mirror ns.Export's contract
  -- -- a failure here is a plain message plus /simx debug material,
  -- never an error escaping the slash handler.
  local bok, text, notes = pcall(ns.BuildUnified, data)
  if not bok then
    ns.lastError = tostring(text)
    ns.Print("Export failed: " .. ns.lastError .. ". Type /simx debug, Ctrl+C, and attach it to a bug report on the add-on's issues page.")
    return nil
  end
  local all = {}
  for _, n in ipairs(ns.Warnings(data)) do all[#all + 1] = n end
  for _, n in ipairs(notes) do all[#all + 1] = n end
  all[#all + 1] = "This is the unified suite export: your character plus every suite section above. For the character string alone, type /simx."
  VulcanSimBenchCharDB = VulcanSimBenchCharDB or {}
  -- The saved copy is a re-display cache, not the export itself:
  -- a container past the cap is shown in the copy box but not kept,
  -- so one huge suite history cannot bloat the per-character saved
  -- file (rewritten at every logout) without bound.
  local MAX_SAVED_UNIFIED = 2 * 1024 * 1024
  if #text <= MAX_SAVED_UNIFIED then
    VulcanSimBenchCharDB.lastUnified = text
  else
    VulcanSimBenchCharDB.lastUnified = nil
    all[#all + 1] = "This unified export is too large to keep as the saved last export; the copy above is complete."
  end
  VulcanSimBenchCharDB.lastUnifiedNotes = all
  if #all > 1 then
    ns.Print("Unified export ready with notes (shown under the text). Ctrl+C (Cmd+C on a Mac) to copy.")
  else
    ns.Print("Unified export ready. Ctrl+C (Cmd+C on a Mac) to copy, then paste into the sim.")
  end
  ns.ShowCopy(text, all)
  return text
end
