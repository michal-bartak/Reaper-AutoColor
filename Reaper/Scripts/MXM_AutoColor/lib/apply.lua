--[[
  apply.lua -- plan / prune / commit.

  Every entry point shares this pipeline, including the GUI's live preview,
  which is just plan() with no commit. Keeping planning pure (it reads entry
  tables and writes nothing) is what makes the preview honest: what it shows is
  literally what Apply would do.

    plan(entries, rules, options) -> ops     no REAPER writes
    commit(ops, desc, options)               the only place that writes

  plan() already drops no-ops, so an unchanged project produces zero ops, which
  in turn means no writes, no undo point, and no project-dirty flag. That is the
  precondition for the auto-apply loop being cheap.
]]

local matcher    = require 'matcher'
local predicates = require 'predicates'
local colors     = require 'colors'
local targets    = require 'targets'
local icons      = require 'icons'
local rulesmod   = require 'rules'

local M = {}

-- reaper_plugin.h UNDO_STATE_* bits; not exposed as Lua symbols.
local UNDO_TRACKCFG, UNDO_ITEMS, UNDO_MISCCFG = 1, 4, 8

local KINDS = { 'track', 'item', 'region', 'marker' }
local ALL_KINDS = { 'track', 'item', 'region', 'marker', 'icon' }

local KIND_UNDO = {
  track = UNDO_TRACKCFG, item = UNDO_ITEMS,
  region = UNDO_MISCCFG, marker = UNDO_MISCCFG,
}

------------------------------------------------------------------- resolving
--- First enabled rule in `list` whose filter passes and whose pattern matches.
--- `list` is the rule list for the entry's own kind, so there is no target
--- check to do: a rule in the track list only ever sees tracks.
--- @param kind  the list's kind when it is not the entry's own -- 'icon'
local function resolve(entry, list, kind)
  kind = kind or entry.kind
  for i = 1, #list do
    local r = list[i]
    if r.enabled and predicates.test(r.only, kind, entry) then
      local hit, why = matcher.test(r, entry.name)
      if why == 'budget' then r._timeouts = (r._timeouts or 0) + 1 end
      if r.invert then hit = not hit end
      if hit then return r, i end
    end
  end
  return nil
end

M.resolve = resolve

--- Folders hand a rule down to their children. `direct[i]` is the rule entry
--- i matched on its own; the result is the rule that applies to it.
---
--- `mode_of(rule)` says how a rule that won a folder treats the children:
---   'off'    -- it does not reach them
---   'force'  -- it overrides theirs; among nested ones the OUTERMOST wins
---   anything else -- it fills the children that have no rule of their own
--- Each rule carries its own mode, 'default' deferring to Options
--- (rules.children_mode).
---
--- A folder whose rule does not propagate passes on what it inherited, so an
--- outer 'fill' still reaches through it.
local function propagate(entries, direct, mode_of)
  local winner, stack = {}, {}
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' then
      local own = direct[i]
      local inh = stack[#stack]
      local fr
      if inh ~= nil and mode_of(inh) == 'force' then fr = inh
      elseif own ~= nil                        then fr = own
      else                                          fr = inh end
      winner[i] = fr

      local push = (fr ~= nil and mode_of(fr) ~= 'off') and fr or inh
      local fd = e.folderdepth or 0
      if fd >= 1 then
        for _ = 1, fd do stack[#stack + 1] = push end
      elseif fd < 0 then
        for _ = 1, -fd do
          if #stack == 0 then break end
          stack[#stack] = nil
        end
      end
    else
      winner[i] = direct[i]
    end
  end
  return winner
end

M.propagate = propagate

--- Map each track entry to the innermost folder containing it; 0 = not in one.
--- A folder PARENT belongs to the folder it opens, together with its children,
--- which is what "group by folder" means when you look at the track panel.
---
--- Where a folder ENDS is decided exactly as the ownership stack in 1b decides
--- it, multi-level close (folderdepth can be -2) included, so the two can never
--- disagree about that. What they differ on is IDENTITY. With `split`, coming
--- back out of a nested folder gives the level we return to a fresh id, so the
--- tracks after a subfolder start a new gradient group instead of resuming the
--- one before it. The project root restarts the same way. Ownership has no such
--- notion and must not grow one: a folder rule reaches the whole folder either
--- way.
---
--- The ids are opaque -- comparing them is the only thing a caller may do.
local function folder_groups(entries, split)
  local fg, stack, next_id = {}, {}, 0
  local root = 0              -- the "in no folder" level, which restarts too
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' then
      local fd = e.folderdepth or 0
      if fd >= 1 then
        next_id = next_id + 1
        fg[i] = next_id
        for _ = 1, fd do stack[#stack + 1] = next_id end
      else
        fg[i] = stack[#stack] or root
        if fd < 0 then
          local inner = stack[#stack]
          for _ = 1, -fd do
            if #stack == 0 then break end
            stack[#stack] = nil
          end
          if split then
            local outer = stack[#stack]   -- nil once we are back at the root
            if outer ~= inner then
              next_id = next_id + 1
              if outer == nil then
                root = next_id
              else
                -- Renumber every slot this folder holds, not just the top one:
                -- a defensive multi-level open (fd >= 2) pushes one id several
                -- times, and a half-renumbered folder would later read as two
                -- containers and split again for nothing.
                for j = #stack, 1, -1 do
                  if stack[j] ~= outer then break end
                  stack[j] = next_id
                end
              end
            end
          end
        end
      end
    end
  end
  return fg
end

M.folder_groups = folder_groups

local function prepare_all(rules)
  for _, kind in ipairs(ALL_KINDS) do
    local list = rules[kind] or {}
    for _, r in ipairs(list) do r._timeouts = nil end
    matcher.prepare(list)
  end
end

M.prepare_all = prepare_all

---------------------------------------------------------------------- icons
--- The icon half of plan(). Tracks only, own rule list, own precedence; no
--- gradients and no items. Ops carry `icon` (the path to write, '' to remove)
--- instead of `rgb`, which is how commit() tells them apart.
--- @return { desired, winner, direct }, number of tracks matched
local function plan_icons(entries, list, clear_unmatched, ops, options)
  local out = { desired = {}, winner = {}, direct = {} }
  if #list == 0 and not clear_unmatched then return out, 0 end

  local direct, matched = out.direct, 0
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' then
      local r = resolve(e, list, 'icon')
      if r then
        direct[i] = r
        if not e.context then matched = matched + 1 end
      end
    end
  end

  local winner = propagate(entries, direct, function(r)
    return rulesmod.children_mode(r, options, 'icon')
  end)
  out.winner = winner

  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' then
      local r = winner[i]
      local cur = e.icon or ''
      if r then out.desired[i] = icons.resolve(r.icon) end
      if not e.context then
        if r then
          if not icons.same(out.desired[i], cur) then
            ops[#ops + 1] = { entry = e, icon = out.desired[i], cur_icon = cur, rule = r }
          end
        elseif clear_unmatched and cur ~= '' then
          ops[#ops + 1] = { entry = e, icon = '', cur_icon = cur, clear = true }
        end
      end
    end
  end
  return out, matched
end

---------------------------------------------------------------------- plan
--- Work out what every entry's colour should be.
--
-- Order of resolution:
--   1a. each object against the rule list for its OWN kind, first match wins
--   1b. folders hand their RULE down to their children (each rule's Children)
--   1c. gradients, over every match each rule now OWNS -- so a folder rule with
--       two colours ramps across the folder rather than painting it one shade
--   2.  rank and group size become a colour
--   4.  track colours flow onto the ITEMS sitting on them, for track rules with
--       FI (force item colour) -- but only where no item rule already claimed them,
--       so an item rule always overrides its track
--
-- Entries flagged `context = true` take part in 1b and 4 but are never written
-- to. That is how "apply to selection" still gets folder inheritance and track
-- cascade right: the unselected parent tracks are present as context.
--
-- @return ops, stats, desired, winner, from_track, grad, direct
--   `winner` is the rule that COLOURS an entry, which for a track inside a
--   folder may be one it inherited. `direct` is the rule it matched by its
--   own name, so a caller can still tell the two apart.
function M.plan(entries, rules, options)
  options = options or {}
  rules = rules or {}

  -- tolerate the old single boolean as well as the per-kind table
  local clear_unmatched = {}
  do
    local cu = options.clear_unmatched
    for _, k in ipairs(ALL_KINDS) do
      clear_unmatched[k] = (type(cu) == 'table') and (cu[k] == true) or (cu == true)
    end
  end

  prepare_all(rules)

  -- 1. who owns each entry, plus its rank within its gradient group
  --    (a gradient needs the group size before any colour can be chosen)
  --
  -- A group is a rule's matches that belong together. `gradient_scope` decides
  -- what separates one group from the next: nothing ('all'), an object the rule
  -- does not win ('run'), a folder edge ('folder'), or either ('both').

  local needs_folders = false
  for _, r in ipairs(rules.track or {}) do
    if r.enabled and r.color2 and
       (r.gradient_scope == 'folder' or r.gradient_scope == 'both') then
      needs_folders = true
      break
    end
  end
  -- Absent means ON. plan() is reached with a bare {} from the tests and from
  -- anything that predates the option, and that must mean the same thing there
  -- as it does through the config, or a preview and an Apply could disagree.
  local split = options.subfolder_splits_range ~= false
  local fg = needs_folders and folder_groups(entries, split) or nil

  local rank, groupsize, gid = {}, {}, {}
  local groups = {}   -- rule id -> { [group id] = count }. Nested rather than a
                      -- concatenated string key: this loop runs over every
                      -- track on every auto-loop tick, and per-entry string
                      -- garbage there is not free.

  -- All per KIND: markers and regions are interleaved by targets.markers, so a
  -- marker must not split a run of regions.
  local last_rule, last_track, last_fold = {}, {}, {}
  local run_seq, both_seq = {}, {}
  local nrun, nboth = 0, 0

  -- An item gradient is confined to one track, whatever the scope. 'run'
  -- already breaks at a track boundary; 'all' otherwise ramps across every
  -- match in the PROJECT, so two tracks each holding matching items share one
  -- ramp and neither gets the full range. Items on different tracks are not a
  -- sequence anyone reads in order, so there is nothing for a ramp to express
  -- between them. Track ordinals are negative to stay clear of run_seq, which
  -- counts up from 1.
  local track_ord, nord = {}, 0
  local function item_group(guid)
    if guid == nil then return 0 end       -- an item with no track to belong to
    local t = track_ord[guid]
    if not t then nord = nord + 1; t = -nord; track_ord[guid] = t end
    return t
  end
  local matched, scanned = 0, 0

  -- 1a. the rule each entry matches on its OWN name.
  local direct = {}
  for i = 1, #entries do
    local e = entries[i]
    if not e.context then scanned = scanned + 1 end
    local r = resolve(e, rules[e.kind] or {})
    if r then
      if not e.context then matched = matched + 1 end
      direct[i] = r
    end
  end

  -- 1b. a folder hands its RULE down to its children, before any gradient is
  --     ranked. This used to run after the colours were chosen, and it copied a
  --     finished colour -- a single value, which a gradient cannot survive. A
  --     folder rule with two colours therefore came out flat across the whole
  --     folder, however many tracks it reached. Propagating the rule instead
  --     puts the children in the SAME gradient group as the parent, so the ramp
  --     spreads over everything the rule ends up owning.
  --
  --     Order within a folder is project order, and the parent is the first
  --     step of its own ramp.
  local winner = propagate(entries, direct, function(r)
    return rulesmod.children_mode(r, options, 'track')
  end)
  local cascade = {}
  for i = 1, #entries do
    if entries[i].kind == 'track' then
      cascade[i] = (winner[i] and winner[i].cascade_items) == true
    end
  end

  -- 1c. gradient grouping, over the EFFECTIVE owner rather than the direct
  --     match, so an inherited track takes part in its folder's ramp.
  for i = 1, #entries do
    local e = entries[i]
    local k = e.kind
    local r = winner[i]

    -- Run bookkeeping happens for EVERY entry, won or not -- an entry this rule
    -- does not win is precisely what ends a run. Context entries take part in
    -- full: targets.tracks returns every track under selected_only and flags
    -- the unselected ones as context, so if grouping skipped them then
    -- "apply to selection" would give different colours from "apply all" for
    -- the very same tracks.
    local fold = (fg and fg[i]) or 0
    local gap  = (r == nil) or (last_rule[k] ~= r.id)
              -- items are enumerated per track, so without this a run would
              -- ramp straight across a track boundary
              or (k == 'item' and last_track[k] ~= e.track_guid)
              -- a REAPER visual spacer is the user drawing the break themselves,
              -- which is a plainer statement of intent than a gap in matches
              or (k == 'track' and e.spacer_above == true)

    if gap then nrun = nrun + 1; run_seq[k] = nrun end
    if gap or last_fold[k] ~= fold then nboth = nboth + 1; both_seq[k] = nboth end

    last_rule[k]  = r and r.id or nil
    last_track[k] = (k == 'item') and e.track_guid or nil
    last_fold[k]  = fold

    if r then
      local scope = r.color2 and r.gradient_scope or 'all'
      local g = 0
      if     scope == 'run'    then g = run_seq[k]
      elseif scope == 'folder' then g = fold
      elseif scope == 'both'   then g = both_seq[k]
      elseif k == 'item'       then g = item_group(e.track_guid) end
      gid[i] = g

      local gg = groups[r.id]
      if not gg then gg = {}; groups[r.id] = gg end
      local n = (gg[g] or 0) + 1
      gg[g] = n
      rank[i] = n
    end
  end

  -- A short ramp is laid out over this many steps and uses the first ones.
  -- Absent means the default, for the same reason as subfolder_splits_range.
  local min_steps = tonumber(options.short_ramps)
                    or rulesmod.DEFAULT_SHORT_RAMPS

  -- where each match sits in its gradient, for the "why is it this colour?" report
  local grad, steps = {}, {}
  for i = 1, #entries do
    local r = winner[i]
    if r then
      groupsize[i] = groups[r.id][gid[i]]
      if r.color2 then
        steps[i] = math.max(groupsize[i], min_steps)
        grad[i] = { rank = rank[i], size = groupsize[i], steps = steps[i], group = gid[i] }
      end
    end
  end

  -- 2. colours
  local desired = {}
  for i = 1, #entries do
    local r = winner[i]
    if r then
      if r.color2 then
        desired[i] = colors.gradient(r.color, r.color2, rank[i], steps[i])
      else
        desired[i] = r.color
      end
    end
  end

  -- 4. track colour -> its items, where the track rule asked for it and no
  --    item rule already claimed the item
  local tcolor, tcascade = {}, {}
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' and e.guid then
      tcolor[e.guid], tcascade[e.guid] = desired[i], cascade[i]
    end
  end

  local from_track = {}
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'item' and desired[i] == nil and e.track_guid then
      if tcascade[e.track_guid] and tcolor[e.track_guid] ~= nil then
        desired[i] = tcolor[e.track_guid]
        from_track[i] = true
      end
    end
  end

  -- 5. ops, already pruned of no-ops
  local ops = {}
  local cleared, unchanged = 0, 0

  for i = 1, #entries do
    local e = entries[i]
    if not e.context then
      local want = desired[i]
      local cur  = colors.from_native(e.color)

      -- A take colour can hide the item colour, so an item is only "already
      -- right" when nothing is masking it.
      local masked = (e.kind == 'item' and e.take_color == true)

      if want ~= nil then
        if cur ~= want or masked then
          ops[#ops + 1] = { entry = e, rgb = want, cur = cur, rule = winner[i],
                            from_track = from_track[i] }
        else
          unchanged = unchanged + 1
        end
      elseif clear_unmatched[e.kind] and (cur ~= nil or masked) then
        ops[#ops + 1] = { entry = e, rgb = nil, cur = cur, clear = true }
        cleared = cleared + 1
      end
    end
  end

  -- 6. icons, appended to the same ops so every caller commits them too
  local icon, icon_matched = plan_icons(entries, rules.icon or {},
                                        clear_unmatched.icon, ops, options)

  local stats = {
    scanned = scanned, matched = matched, unchanged = unchanged,
    writes = #ops, cleared = cleared, icon_matched = icon_matched,
  }

  -- `desired`, `winner`, `from_track` and `grad` are parallel to `entries`. The auto
  -- loop needs `desired` to tell "the user recoloured this" from "we set it";
  -- the GUI preview needs all three so it can show what Apply will ACTUALLY do
  -- rather than re-deriving a guess. `icon` holds the same for icons:
  -- { desired = resolved path, winner, direct }, also parallel to `entries`.
  return ops, stats, desired, winner, from_track, grad, direct, icon
end

--- Per-rule match counts under true first-match-wins, plus how many objects
--- each rule WOULD have matched had an earlier rule not taken them. The
--- "shadowed" number is what explains most "why isn't my rule working".
function M.tally(entries, rules)
  prepare_all(rules)
  local won, shadowed = {}, {}
  for _, kind in ipairs(ALL_KINDS) do
    for _, r in ipairs(rules[kind] or {}) do won[r.id], shadowed[r.id] = 0, 0 end
  end

  local function count(e, list, kind)
    local taken = false
    for _, r in ipairs(list) do
      if r.enabled and predicates.test(r.only, kind, e) then
        local hit = matcher.test(r, e.name)
        if r.invert then hit = not hit end
        if hit then
          if taken then shadowed[r.id] = shadowed[r.id] + 1
          else won[r.id] = won[r.id] + 1; taken = true end
        end
      end
    end
  end

  local icon_list = rules.icon or {}
  for i = 1, #entries do
    local e = entries[i]
    if not e.context then
      count(e, rules[e.kind] or {}, e.kind)
      if e.kind == 'track' and #icon_list > 0 then count(e, icon_list, 'icon') end
    end
  end
  return won, shadowed
end

--- Plan a reset to default colours.
-- @param mode 'matched' -- only objects the current rules claim (the closest
--                          honest answer to "things this tool coloured")
--             'all'     -- every object that has any custom colour
-- The 'selected' scope is expressed by passing only selected entries.
function M.plan_clear(entries, rules, mode, options)
  -- For 'matched', ask the real pipeline what it would claim rather than
  -- re-resolving here. That matters for items coloured by a track rule's
  -- cascade: no ITEM rule matches them, but the rules did put that colour
  -- there, so releasing them is exactly what the user means.
  local claimed, from_track
  if mode == 'matched' then
    local _, _, desired, _, ft = M.plan(entries, rules or {}, options or {})
    claimed, from_track = desired, ft
  end

  local ops = {}
  for i = 1, #entries do
    local e   = entries[i]
    local cur = (not e.context) and colors.from_native(e.color) or nil
    local masked = (not e.context) and e.kind == 'item' and e.take_color == true
    if cur ~= nil or masked then            -- nothing to clear on a default colour
      local take = (mode ~= 'matched') or (claimed[i] ~= nil)
      if take then
        ops[#ops + 1] = { entry = e, rgb = nil, cur = cur, clear = true,
                          from_track = from_track and from_track[i] or nil }
      end
    end
  end
  return ops
end

--- Plan removing track icons. Same modes as plan_clear.
function M.plan_clear_icons(entries, rules, mode, options)
  local claimed
  if mode == 'matched' then
    local icon = select(8, M.plan(entries, rules or {}, options or {}))
    claimed = icon.desired
  end
  local ops = {}
  for i = 1, #entries do
    local e = entries[i]
    if e.kind == 'track' and not e.context and (e.icon or '') ~= ''
       and (mode ~= 'matched' or claimed[i] ~= nil) then
      ops[#ops + 1] = { entry = e, icon = '', cur_icon = e.icon, clear = true }
    end
  end
  return ops
end

-------------------------------------------------------------------- commit
--- Write the planned ops. The ONLY function in the project that changes colours
--- or icons.
-- @param options { no_undo = bool, from = int, deadline = number }
--        no_undo  -- for the auto loop, which must not add an undo point every
--                    time a track is renamed.
--        from     -- index to start at, so a queue can be drained over several
--                    calls without copying the remainder each time.
--        deadline -- an absolute reaper.time_precise() value to stop at. The
--                    clock is read once per WRITE, which is the only thing here
--                    that costs anything; an earlier version budgeted the loop
--                    that merely copied op references into a batch, where 4 ms
--                    buys about fifteen thousand iterations, so the whole queue
--                    went out in one tick and the chunking never happened.
-- Sets `op.done` on every op it attempted, true when the write landed. The auto
-- loop needs that to record what it actually put there rather than what it
-- intended to.
-- @return written, failures, next_index
function M.commit(ops, desc, options)
  options = options or {}
  local n    = #ops
  local from = options.from or 1
  if from > n then return 0, {}, from end

  local deadline = options.deadline
  local big = (n - from) >= 50
  if big then reaper.PreventUIRefresh(1) end
  if not options.no_undo then reaper.Undo_BeginBlock() end

  local mask, written, failures = 0, 0, {}
  local i = from
  while i <= n do
    local op = ops[i]
    local ok, err
    if op.icon ~= nil then ok, err = targets.set_icon(op.entry, op.icon)
    else                   ok, err = targets.set(op.entry, op.rgb) end
    op.done = ok == true
    if ok then
      written = written + 1
      mask = mask | (KIND_UNDO[op.entry.kind] or 0)
    elseif err then
      failures[#failures + 1] = err
    end
    i = i + 1
    if deadline and i <= n and reaper.time_precise() >= deadline then break end
  end

  if not options.no_undo then
    reaper.Undo_EndBlock(desc or 'Colorize by name', mask)
  elseif written > 0 then
    reaper.MarkProjectDirty(0)
  end
  if big then reaper.PreventUIRefresh(-1) end

  if written > 0 then
    reaper.UpdateArrange()
    reaper.TrackList_AdjustWindows(false)
  end

  return written, failures, i
end

---------------------------------------------------------------- one tab
--- Keep only one tab's ops: icon ops for 'icon', otherwise the colour ops on
--- objects of that type -- plus, for 'track', the items a track rule's FI
--- colours, since that colour is the track rule's doing. Filtering the plan
--- rather than the enumeration keeps the colours identical to a whole-project
--- apply.
function M.only_kind(ops, kind)
  local out = {}
  for _, op in ipairs(ops) do
    local is_icon = (op.icon ~= nil)
    local mine = is_icon or op.entry.kind == kind
                 or (kind == 'track' and op.from_track == true)
    if (kind == 'icon') == is_icon and mine then
      out[#out + 1] = op
    end
  end
  return out
end

--- scanned/matched counted for one tab, in place of the whole plan's.
local function kind_stats(entries, kind, desired, icon_desired)
  local is_icon = (kind == 'icon')
  local want = is_icon and 'track' or kind
  local per = is_icon and icon_desired or desired
  local scanned, matched = 0, 0
  for i, e in ipairs(entries) do
    if e.kind == want and not e.context then
      scanned = scanned + 1
      if per[i] ~= nil then matched = matched + 1 end
    end
  end
  return { scanned = scanned,
           matched = is_icon and 0 or matched,
           icon_matched = is_icon and matched or 0 }
end

--------------------------------------------------------------- convenience
--- Enumerate, plan and commit in one go.
-- @param scope { selected_only=bool, want_tracks=bool, want_items=bool,
--               want_markers=bool, kind=string (write only this tab's) }
function M.run(proj, rules, options, scope, desc)
  scope = scope or {}
  local entries = targets.all(proj, scope)
  local ops, stats, desired, _, _, _, _, icon = M.plan(entries, rules, options)
  if scope.kind then
    ops   = M.only_kind(ops, scope.kind)
    stats = kind_stats(entries, scope.kind, desired, icon.desired)
  end
  local written, failures = M.commit(ops, desc, options)
  stats.written = written
  stats.failures = failures
  local n, ni = 0, 0
  for _, op in ipairs(ops) do
    if op.done then
      if op.icon ~= nil then n = n + 1 end
      if scope.kind == 'track' and op.entry.kind == 'item' then ni = ni + 1 end
    end
  end
  stats.icons_written = n
  stats.items_written = ni           -- FI, when only the Tracks tab was applied
  return stats
end

return M
