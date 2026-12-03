# Decisions

Why this is built the way it is. Kept because several of these look arbitrary
until you know what was tried first.

## Why build it at all

SWS Auto Color matches with `stristr` — case-insensitive **plain substring**,
two call sites in `Color/Autocolor.cpp`, no wildcard handling anywhere. It also
has **no item support at all** (`MediaItem` appears zero times in that file).
A [PR adding regex](https://github.com/reaper-oss/sws/pull/1291) was closed
unmerged in Feb 2025 over the macOS 10.5 deployment target and the risk of an
invalid pattern crashing REAPER at startup.

REAPER itself has nothing — zero hits for "auto color" across the 6.0 → 7.80
changelog. No ReaScript covers tracks + items + regions together.

See [RESEARCH.md](RESEARCH.md) for the full survey.

## The regex engine is hand-written

**PCRE is not available.** The only ReaScript binding (Mavriq Lua Batteries)
ships Lua 5.3 while REAPER 7 uses 5.4, and has an open, unanswered issue: *hard
crash when requiring a module on Apple Silicon*. Lua patterns can't express
alternation or `{n,m}`.

So: recursive-descent parser → flat instruction program → **iterative**
backtracking VM. Iterative rather than recursive so step-counting is one
decrement in one loop, with no Lua call-stack depth risk.

**The step budget is the load-bearing part.** This runs on REAPER's UI thread,
so a pathological pattern must never hang the DAW. `(a+)+$` and friends give up
after 20,000 steps and report `'budget'`, which the matcher treats as no-match
and the GUI flags with an amber badge. A wrong answer beats a beachballed DAW.
Supporting pieces: a `PROGRESS` opcode that fails zero-width loop iterations, a
compile-time cap on `{n,m}` expansion and program size, and a mandatory-literal
prefilter that gates the VM behind one C-level `string.find`.

Case folding happens **at compile time** — classes are 0–255 lookup tables, so
matching is one table index per byte and the subject is never lowercased.
Folding must happen *before* negation: `[^a-z]` under `(?i)` folded afterwards
re-admits exactly the characters the class excluded. That was a real bug.

## One rule list per object kind

v1 had a single ordered list where each rule carried track/item/region/marker
checkboxes. v2 has one list per kind, which:

* makes precedence per-kind, so reordering track rules cannot change which
  region wins;
* lets each tab offer only filters that mean something — folder filters exist on
  Tracks and Icons and nowhere else;
* removes the "targets nothing" state entirely.

Migration splits a multi-target rule into one rule per kind, preserving relative
order, with fresh ids for the copies.

## Track icons are a list of their own

Icons could have been a field on track rules. They are a fifth list instead
(`rules.icon`, the **Icons** tab) so that icons have their own precedence: a
track's colour and its icon often come from different rules, as they did in
SWS, where a rule with no icon does not claim a track's icon. `rules.KINDS`
includes `icon`, so config, the GUI tabs and the tallies pick it up; `apply.lua`
keeps a colour-only kind list, and `plan()` appends the icon ops to the colour
ops so every caller commits both.

* **Folder propagation is per rule** (`children`: default / off / fill /
  force). Icons had it first; track colours gained it in config v4, with
  `default` deferring to an Options value per list (`propagate_folders`,
  `propagate_icons`). Options keep the common case in one place; the rule
  carries the exception. Icons default to off -- a folder icon handed to every
  child says less than a colour ramp does. Both go through
  `apply.propagate(entries, direct, mode_of)` with `rules.children_mode`
  resolving `default`. Items, regions and markers have no folder structure,
  so no Children column.
* **v4 migration is behaviour-preserving.** Track rules start at `default`.
  Icon rules at `off` -- v3's only default -- become `default`, which
  resolves to the same off; `fill` / `force` were chosen and stay. The bump
  stops an older build saving the file back without the track rules' modes.
  The Options label "fill gaps" became "fill", matching the rule combo.
* **A folder whose rule does not propagate passes on what it inherited**, so an
  outer fill still reaches the tracks inside it.
* **No gradients and no items.** Both are colour concepts.
* **Matching FX names was deferred.** "Kontakt → keys icon" is tempting, but
  the FX name depends on the plugin and on the preset or rename the user
  applied, neither of which the rules control. *has an instrument* covers the
  robust part.
* The config went to **v3** for the new list, so an older build opens a v3 file
  read-only instead of saving it back without the icon rules.

## Two ways to make items follow their track, and they are not equal

| | mechanism | after copy/paste to another track |
|---|---|---|
| **FI** (force item colour) on a track rule | writes the track's colour onto the item | stale unless the destination rule also cascades |
| **reset unmatched items** | removes the item's colour so REAPER draws it from the track | correct instantly, cannot go stale |

An item with no custom colour is drawn by REAPER in its track's colour, live.
So the second is usually right, and the first is for when items should
deliberately differ. `clear_unmatched` is **per kind** for exactly this reason:
clearing unmatched items is desirable, clearing unmatched *tracks* would strip
every colour set by hand.

The column was headed **Items**, which read as "tick to colour this track's
items" -- yet unticked items already show the track's colour. Renamed **FI**,
*force item colour*, to say what it adds: a colour written into the item.

## Colours are written to the item, and takes are cleared

A custom colour on a **take** overrides the item's, depending on a REAPER
preference. Take colours also travel with a copy/paste, which is how a stale one
arrives on a track where it means nothing. So writing an item colour clears the
colour on **every** take of that item — not just the active one, or switching
takes brings the stale colour back.

Consequence: an item whose colour is already correct but is *masked* by a take
colour is not "up to date". Items carry a `take_color` flag from the scan so the
no-op pruning does not skip them.

## No rules for takes

Take names are auto-derived from the track (`$tracknumber-$track` by default)
and are **not** updated when the track is renamed — so they are a stale snapshot
of the track name, and matching them would mostly duplicate matching the track
using an older copy of the same string. Real take colouring is per-instance and
semantic ("this one is a keeper", "this is pass 3"), which REAPER already covers
with recording-pass auto-colour and take ranking.

## The master track is not supported

REAPER does not honour a custom colour on it — not through this tool and not
through REAPER's own track-colour action. An earlier build offered a "master
track" filter; a saved rule still using it is **disabled** on load rather than
silently losing the filter, because a master rule with an empty pattern would
otherwise become a rule matching *every* object.

## Clearing a marker colour without the 7.62 API

`SetProjectMarker4` reads colour 0 as "leave unchanged", which was taken to
mean that REAPER before 7.62 cannot clear a marker colour at all. It can: a
colour without the `0x1000000` bit is stored but drawn as the default, and
REAPER's own *Set marker near cursor to default color* clears exactly that way.
So without `SetRegionOrMarkerInfo_Value` the clear writes the current colour
with the bit dropped (any non-zero value for black, whose RGB part is 0).

Rejected:

* **The native actions**, driven by moving the edit cursor. Measured: the region
  one did nothing with the cursor inside the region; the marker one cleared only
  the first of two markers at one position, and reached one half a second away.
* **Delete and re-add** with `AddProjectMarker2(color = 0)`: a new GUID, and the
  hidden flag (7.36+) is lost.

7.62+ keeps writing `I_CUSTOMCOLOR = 0`. That is what a never-coloured marker
holds, so a ruler lane's colour certainly shows through; a value without the
bit was not tested against lane colours.

The same value exposed a reading bug. `from_native` took any non-zero value for
a colour, so a marker cleared by REAPER's action or by SWS's "None" read as
coloured, and a rule wanting that colour saw it as already right and wrote
nothing. It now requires the enable bit, for every object type.

## The preview is the plan

`apply.plan()` is pure: it reads entry tables and writes nothing. The GUI preview
is literally that function's output, so the two cannot tell different stories —
the usual failure mode for a tool with both a preview and a background worker.
It has drifted twice and both were caught by tests comparing preview colour
against what Apply wrote, object by object.

The window re-reads the project on a settle timer as well as on the change
counter. The counter alone is not a brake: dragging an item bumps it on every
frame, so the window was re-reading every name, GUID and colour in the project
at frame rate for as long as the mouse moved — while the auto-apply loop was
doing its own scanning alongside. The cost of the timer is that the preview can
sit a quarter of a second behind the project, which is below the threshold where
anyone reads it as staleness rather than as drawing.

## The pattern tester is a scratch pad, not a rule inspector

It used to run the SELECTED rule's pattern against a typed name, plus a button
that fetched the selected track's name. Both couplings were backwards: to try
an expression you first had to commit it to a rule, and the thing you most want
while designing a pattern is somewhere to get it wrong without touching your
rule set.

So the panel now owns its three inputs -- mode, pattern, name -- and reads
nothing from the selection or the project. Case folding is not offered: a
pattern being worked out is tried against a name you typed, and `(?i)` covers
the rare case for regex.

The rule-level advisory notes ("matches every track", "this gradient collapses
to one colour") moved out with it, to under the rule table, beside the rule
they are about.

## The background loop must not be obnoxious

* **Never reverts a hand-picked colour.** If an object's colour differs from
  what we last wrote while its name is unchanged, the user chose it — leave it
  alone until the name changes or Apply Now is pressed. Without this the tool
  reverts every manual colour within 200 ms and is unusable.
* **No undo points.** An undo point per rename shreds the undo history, and
  colours are fully re-derivable. `MarkProjectDirty` only.
* **Writes nothing when nothing changed**, so the change counter does not tick
  and the loop does not retrigger itself. The counter is re-read *after*
  committing for the same reason.
* Tracks are swept every tick that changed anything; items and regions follow
  once the project has settled, and only when something says they need it (see
  below), in time-budgeted chunks.
* Apply Now clears the override marks through an ExtState counter — the loop
  lives in a separate Lua state and cannot be reached any other way. Clearing
  the flag is not enough: `applied` must be cleared too, or the next sweep
  re-detects the manual colour and sets it straight back. It must also drop both
  enumeration snapshots and reset the change counter: what the loop *would* do
  has changed while the project has not, and the hand-picked colours it is being
  told to take back are by definition ones no project change is coming for.
* **Only what was actually written is remembered as ours.** `applied` used to be
  recorded at plan time, so a write that failed — or one still queued when the
  rules changed — left the cache claiming a colour the object never had. The
  next sweep reads that difference as a hand-picked colour and retires the
  object from the rules permanently. `commit()` marks each op it attempted, and
  only those are recorded.
* **A write can outlive the object it was planned for.** Chunking means ops are
  committed a tick or more after they were planned, and the user can delete a
  track in between. Every write goes through `ValidatePtr2` first; a vanished
  object is skipped silently, because nothing failed — the plan was simply made
  before it was deleted.

## The loop cannot tell a fader move from a rename

`GetProjectStateChangeCount` is a single project-wide integer: *"returns an
integer that changes when the project state changes"*. There is no per-kind
counter and nothing that says what changed. So a fader move, an FX tweak and a
track rename all arrive identically, and the loop used to pay full price for
each — three full track enumerations, one full item enumeration and three plans
over every object in the project, for a fader.

Three things narrow that down, cheapest first.

**The enumeration is compared with the last one.** Reading names is the only way
to see a rename, so the enumeration itself cannot be skipped — but *planning* is
the expensive half, and it is skipped when the reading is identical to the one
the last sweep planned from. The comparison is element-by-element over the
fields `plan()` reads, rather than a hash: exact, no collisions to reason about,
and it costs one pass of cheap comparisons. Order is part of it, because moving
a track changes no name and no colour but does change folder inheritance and
where a gradient's runs begin. `context` is deliberately excluded — the loop
always enumerates with the same options, and the cold sweep sets that flag on
the very track entries it borrows.

**Items and regions are gated.** They outnumber tracks by orders of magnitude,
so the cold sweep runs only when: a track really changed, the item or marker
count changed (two O(1) calls), the rules changed, or `cold_interval` has
passed. A burst of mixing now costs one sweep per interval instead of one per
change.

**A track change has to be latched.** It is an edge, and the settle it triggers
arrives two ticks later — by which time the tracks match the snapshot again and
the reason for sweeping has evaporated, leaving a renamed track's items
uncascaded. So `cold_owed` is set when the change is seen and cleared only by
the sweep itself. Counts need no latch: they are compared against the last cold
sweep, not the last tick.

**The safety net is not optional.** One edit is invisible to every signal above:
renaming an item *in place* adds nothing, removes nothing and touches no track.
A declined sweep therefore stays pending and runs anyway once `cold_interval`
has passed — from the *idle* path if need be, because the project need not
change again for that rename to still be waiting. `cold_interval = 0` declines
nothing, which is exactly what this did before the gate existed.

Deliberately not used: `Undo_CanUndo2`, whose description string would say what
the last change was. Not every change makes an undo point, and the strings are
translatable through a LangPack.

## Matching the same name twice is free

The loop re-tests the same names against the same rules on every sweep, and a
project holds far fewer distinct names than objects — `01-Gtr L`, `02-Gtr L` and
so on collapse to one entry per rule. So a rule remembers its answers in `_memo`,
keyed by the name alone.

That key is only sound because the memo's lifetime is owned by one function.
`matcher.prepare()` drops it the moment the rule's compiled matcher changes, and
`compile()` returns the *same* object for an unchanged (mode, pattern, ci) — so
an ordinary sweep keeps the memo while an edited pattern loses it. Every rule
change goes through `clear_cache()`, which recompiles, so that path invalidates
too. Values are small integers rather than booleans so that "gave up on the step
budget" survives the cache: it still reads as no-match, and the GUI still badges
it.

Measured on 200 tracks / 4000 items / 100 regions with the starter rules: the
window's per-recompute cost (`tally` + `plan`) went from 15.3 ms to 2.9 ms.

## Gradients restart per group

`gradient_scope` is per rule (`all` / `run` / `folder` / `both`, default `run`),
because the setting is meaningless without `color2`, which is per rule.

Grouping is a group index folded into the key that pass 1 already counts
matches under. Three things it must get right:

* **Per kind.** `targets.markers` interleaves markers and regions, so a marker
  must not split a run of regions.
* **Same rule, not merely "matched".** A run is a stretch won by the *same*
  rule, so `String1, Bass, String2` is two groups.
* **Context entries take part in full.** `targets.tracks` returns every track
  under `selected_only`, flagging the unselected ones as context. If grouping
  skipped them, *apply to selection* would compute different colours from
  *apply all* for the very same tracks. This is a correctness invariant, not an
  optimisation, and it is pinned by a test.

Items additionally break on a change of track — they are enumerated per track,
so without it a run would ramp straight across a track boundary. Folder scope is
tracks only: nothing else has folder structure, and for items the ordering
inside a folder (track order, then item order) is not something anyone can
predict from the arrange view.

**A REAPER visual spacer ends a run.** Spacers are not objects, so they never
reach the entry list. They are a track attribute —
`I_SPACER : int * : 1=TCP track spacer above this track` — so the flag lives on
the track *below* the gap, at the cost of one extra `GetMediaTrackInfo_Value`
per track. Honoured automatically rather than given its own scope value:
inserting a spacer states the grouping in REAPER's own UI, which is a plainer
signal than an incidental gap in what a rule happens to match. `folder` scope
ignores it — that scope is structural and a spacer is visual. On a REAPER
without spacers the parameter reads 0, so no version guard is needed.

**Defaults differ by kind**, deliberately. Tracks and items default to `run`;
regions and markers default to `all`. A song's regions are interleaved —
`Verse, Chorus, Verse, Chorus` — so a rule matching one of them rarely wins two
in a row, and defaulting them to runs would leave every group with a single
member and the gradient invisible. Contiguous blocks are the norm for tracks and
the exception for regions, so the default follows the reality rather than
consistency for its own sake.

The folder container map decides where a folder ENDS exactly as the ownership
stack in pass 1b does, multi-level close included, so the two can never disagree
about that. What they differ on is container IDENTITY — see the subfolder split
below. `groups` is a nested table rather than a concatenated string key: pass 1
runs over every track on every auto-loop tick, and per-entry string garbage
there is not free.

### A subfolder splits the range around it

`subfolder_splits_range`, a global option in **Options → Folders**, default on.
Coming back out of a nested folder gives the level returned to a fresh container
id, so under `folder` scope the tracks after a subfolder start a new ramp rather
than resuming the one before it. It lives in `folder_groups` alone: every id is
opaque, so nothing downstream — `rank`, `groupsize`, `colors.gradient` — needed
to change.

The project root splits the same way, so a top-level folder ends the top-level
range too. The alternative was to exempt it, on the grounds that the root is
"in no folder" rather than a parent with a range of its own. Symmetry won: a
folder is a visible break in the track panel wherever it sits, and one rule is
easier to hold than one rule with a depth-0 exception. The price is real and
accepted — a stretch of one track gets the first colour, so a folder made mostly
of subfolders comes out flat. The tooltip and the docs say so.

`gradient_scope = 'both'` is untouched by the option, and provably so: it starts
a new group whenever the container id changes, and re-issuing an id at a close
lands on exactly the boundaries the old id already crossed. `run` never builds
the container map at all. Only `folder` scope can see the setting.

Ownership propagation (pass 1b) must not grow the same notion. A folder rule
reaches the whole folder either way; splitting identity there would change
inheritance, which is a different question from where a ramp restarts.

No config version bump, as above — but note this one is a **default-on change of
appearance** for anyone upgrading, not just a new default for new installs. It
was chosen over grandfathering existing configs onto the old behaviour, which
would have left the option off for exactly the people most likely to want it.

It also exposed a latent bug worth recording: `normalize_options` coerced
booleans with `out[k] = (v == true)`, ignoring `spec.default`. With no
default-true boolean in the schema that had never mattered; the first one would
have shipped OFF for every existing user, because their file has no such key.
Booleans now fall back to `spec.default` on any non-boolean, which is what the
enum and number branches already did.

No config version bump. A missing `gradient_scope` defaults to `run`, and
because rule edits do not repaint the project, any change of appearance waits
for the next Apply — the same as editing a colour.

**Deliberately not built:** an "auto" mode that picks between run and folder by
inspecting the project. Colour would then depend on a global heuristic that
flips on a single structural edit, with nothing in the UI explaining why.

### Short ramps

`short_ramps`, a global option in **Options → Gradients**, default 4.
A group smaller than N is coloured as steps 1..size of an N-step ramp,
so a 2-track run no longer puts both end colours side by side. It is the last
step of `plan()` only — the denominator becomes `max(groupsize, N)` — so
grouping, `rank` and `colors.gradient` are untouched. Values below 3 change
nothing: a ramp of one is flat and a ramp of two already spans both ends.

Named *Short ramps*, shown as "up to N", rather than *Minimum gradient steps*:
the value is the largest ramp it changes, and "minimum" suggested the
opposite. It also matches the docs section that explains it.

**Default 4 for everyone, upgrades included** — a default-on change of
appearance, as with the subfolder split above and for the same reason:
grandfathering existing configs onto 0 would leave the option off for the
people with the most short ramps already painted. Nothing repaints on upgrade
by itself; a project changes when auto-apply starts on it or at Apply Now, and
setting the option to off first leaves every project as it was. The default
lives in `rules.DEFAULT_SHORT_RAMPS`, shared by the config default and
`plan()`'s fallback for a bare options table, so a preview and an Apply agree.
The grouping tests pin `short_ramps = 0`: they are about where a group
starts and ends, which padding would blur.

No config version bump: a missing key means the default, and an older build
saving the file drops only this one option back to 4. A bump would instead
open the file read-only there, losing every rule edit.

Global rather than per rule: one number covers the complaint, and the Colour
column already holds two swatches, a remove button and the spread combo. The
right N arguably depends on how far apart a rule's two colours are; a per-rule
override can be added later without changing the global's meaning.

Colour 1 stays the anchor and the padding goes at colour 2's end, so a short
ramp still starts where a long one does. Centring the used steps was not
chosen: the first member would then no longer carry the rule's first colour.

It is a minimum, not a fixed denominator. A per-rule fixed `gradient_steps`
(so that adding a member does not move the existing ones) would also fix
gradient instability, but needs an answer for groups larger than N; not built.

### Folders propagate a RULE, not a colour

Folder inheritance used to run *after* the gradient was computed: pass 1 ranked
each rule's direct matches, pass 2 turned rank into a colour, and pass 3 copied
that finished colour down to the children. A colour is one value, so a gradient
could not survive the copy — a folder rule with two colours painted the whole
folder its first shade, however many tracks it reached. There was no way to say
"ramp down this folder" with one rule, because the only rule that matched was
the parent, and a group of one is flat by definition.

The fix inverts it. Propagation moved *before* ranking and now hands down the
**rule** (pass 1b); the ranking loop then groups on that effective owner rather
than on the direct match. Children land in the same gradient group as their
parent, so the ramp spreads over everything the rule ends up owning, in project
order, with the folder as its first step. Nothing downstream changed: `rank`,
`groupsize` and `colors.gradient` never knew where a winner came from.

`force` therefore no longer flattens a gradient — it *widens* it, because the
folder's rule takes every descendant including ones with rules of their own.
The warning that used to predict the collapse is gone. The "folder-parents-only
filter" warning survives but is now conditional on the rule's effective
Children being off, which is the only case left where each parent really is
alone in its group.

`plan()` returns `direct` alongside `winner` for this reason: `winner` is who
COLOURS an entry, `direct` is what it matched by name, and the preview needs
both — it flags a track as inherited from `direct`, and names the responsible
rule from `winner`. Before, an inherited track had no rule to name at all.

Cost: three passes over the entries where there was one, since ownership has to
be settled before ranking can start. All O(n), no per-entry allocation, and the
one that was removed (pass 3's colour copy) was the same shape. The auto-loop
budget is unaffected.

## Config

One global JSON file at `<resource path>/MXM_AutoColor/config.json`, kept
**outside** `Scripts/` so reinstalling the scripts cannot clobber it. JSON
because patterns legitimately contain `| , = : [ #` and backslashes, so any
delimiter scheme needs escaping anyway. Encoded on a single line with sorted
keys: stable diffs, and safe to round-trip through ExtState, which documents
newlines as unsupported.

**Never serialise a live rule.** Rules carry runtime scratch (`_m`, `_err`,
`_timeouts`, `_memo`) once prepared, and the compiled matcher contains
character-class tables with integer keys, which is not encodable as a JSON
object. That silently
broke every save after the first preview until `config.serializable()` existed.

## Importing SWS Auto Color

Worth doing because the translation is genuinely exact, not a best effort: SWS
matches with `stristr` — case-insensitive plain substring — and applies the
first rule that matches. That is one specific point in this tool's matcher
space (`mode='substring'`, `ci=true`) with this tool's own precedence, so an
ordinary name rule crosses over unchanged. Retyping the list by hand was the
biggest single reason not to switch.

**Imported once, not read live.** Reading SWS's file on every apply would make
it a second source of truth, and the point of importing is to stop using SWS —
which the conflict banner already tells people to do.

**What cannot be expressed arrives switched off, with the reason in the rule's
NAME.** The rule list renders `label`; nothing in it renders `note`. Putting
the explanation only in the note would have been an explanation nobody can
read. Silently dropping those rules would have been worse: the user would have
no idea which parts of their setup did not survive.

**An unsupported rule keeps its keyword as its pattern**, rather than being
emptied. An empty pattern with no predicate matches *every* object — the rule
warnings say exactly that — so a user re-enabling one out of curiosity would
repaint the whole project. `(MIDI input)` read as a substring matches nothing,
which is the safe inert state, and it still shows what the rule used to be.

**Gradient is the one sentinel that imports enabled**, because it maps exactly:
SWS ramps its global `ColorGradients` across every track *that rule* matched,
in track order, and `gradient_scope = 'all'` is already defined as one ramp
across every match. First-match-wins on both sides makes "matched" and "won"
the same set. Two differences are left alone: `colors.lerp` interpolates in HSL
where SWS lerps per channel in RGB (identical for the default black-to-white,
and the HSL ramp is the better one — see *Gradients restart per group*), and
`propagate_folders` can hand a folder's rule to its children before grouping,
which SWS has no equivalent for.

**Losing `(ignore)` is the only loss that changes which *other* rule wins.** In
SWS it matches, leaves the object alone, and blocks every rule below it. The
rest merely fail to colour something, so `(ignore)` gets a longer sentence in
its name.

**The import confirms before it acts, not after.** It reported what it had
already done, which is a receipt, not a decision -- and the one number worth
seeing beforehand is how many rules arrive switched off. Reading SWS is cheap
and changes nothing, so the scan is split from the merge: `scan_sws()` parses,
the dialog shows the counts, and `merge_sws()` runs only on a yes. Cancelling
costs a parse and leaves no snapshot.

The dialog counts; it does not explain. Why a rule could not come across is a
table in the documentation, not something to read in a modal with a Yes button
waiting -- the rule's own name still carries the reason, which is where it is
useful.

**The import only ever adds, and there is no replace mode.** It began as a menu
offering Append or Replace, and the Replace half was all cost: it had to
confirm, it had to explain that the Items tab would end up empty because SWS
has no item rules to refill it with, and it was the only way the feature could
destroy something. Remove Rules already empties the set and already asks, so
"replace" is those two buttons in the order the user can see. Dropping it took
the confirm, the caveat and a whole branch of `merge()` with it, and left a
feature that cannot lose a rule the user wrote.

With one action left, the menu had nothing to offer either — the button acts
directly. It keeps no `...`, which in this window means "opens something".

**Imported rules land at the end of each list.** The user's own rules are the
ones they tuned; an SWS `(any)` catch-all arriving above them would repaint the
project on the next auto tick. The SWS rules keep their order among themselves,
so their internal precedence survives, and dragging them higher is one gesture
away.

**The colour decode does not go through `colors.lua`.** `colors.norm` masks
`0x1FFFFFF`, which drops SWS's `PORTABLE_FLAG` at `0x2000000` and folds the
negative sentinels into large positives, so every "random" and "parent" rule
would have read as a real colour. `colors.from_native` additionally answers
`nil` for 0, which would have turned every *black* SWS rule into the default
grey. Only the legacy unflagged branch goes through the host, and only because
that one genuinely needs the machine's byte order.

**Auto-detect only, no file picker.** The package has no JS_ReaScriptAPI
dependency, no file dialog and no shell-out anywhere; adding one for this would
have been the first, and the file is always in the same place.

### Two things the third button turned up

The row's `FS * 13` button width no longer fit three buttons — the dialog is
`FS * 42` less `MODAL_PAD` each side — so the width is derived from the content
region instead. That also survives the text-size slider, which sits three
sections above it and a constant did not.

The other came from the menu that no longer exists, and the guard was kept
anyway. The dialog dismisses itself on any click that is not hovering it, and an
ImGui popup is a separate **root** window, not a child — so a click inside one
closed Options underneath, and Escape closed the dialog rather than the popup.
Both dismissals are now suspended while any popup is open. The Folders dropdown
in the same dialog opens a popup by the same mechanism; nobody had reported it
misbehaving, but the guard is correct for it either way.

## GUI constraints worth knowing

ReaImGui has effectively **one look, and it is dark** — no `StyleColorsLight`,
no `SetStyleColor`, and it does not follow REAPER's theme.

Things that cannot be done, each discovered the hard way:

* **Tables cannot be rounded**, and their border thickness is not adjustable.
  Only prominence, via `Col_TableBorderLight` / `Col_TableBorderStrong`.
* **`TableFlags_Resizable` forces `BordersInnerV` back on** (`TableFixFlags` in
  Dear ImGui). Resizable columns and no vertical grid lines are mutually
  exclusive, so the two travel together in the theme.
* **`Col_ModalWindowDimBg` cannot be controlled.** ImGui paints it during
  `Render()`, after every `PushStyleColor` has been popped, so it always uses
  the style default — which in the dark style is near-white and *brightens* the
  window. Dimming uses `StyleVar_Alpha` instead, which is global and consulted
  as each widget draws, so it reaches inside child windows. A draw-list rect
  does not: scrolling tables and `BeginChild` panels are separate child windows
  drawn afterwards.
* **Small caps are not achievable.** No font-variant, and no access to a font's
  baseline or ascent — ImGui lays items out by their tops, so mixing two sizes
  on one line can only ever approximate baseline alignment.
* `ColorEdit3` with `NoInputs` takes the **full item width**, so swatches need
  an explicit `SetNextItemWidth` to match square icon buttons.
* `DragDropFlags_SourceNoPreviewTooltip` makes anything drawn inside the source
  block land **inline in the window** instead of following the cursor.
* **A popup cannot be told to stay open.** ImGui owns the visibility state and
  closes it on a click outside, on Escape, and on losing focus; no
  `PopupFlags_*`, `WindowFlags_*`, `ConfigFlags_*` or `ConfigVar_*` value in
  0.10 changes that — all four sets were read end to end. The way out is not to
  stop using a popup but to stop trusting its state: keep the flag yourself and
  re-`OpenPopup` from it every frame.

DPI needs no work: ReaImGui reports logical units and rasterises at device
resolution. Every dimension is a multiple of `GetFontSize`. Multiplying by
`GetWindowDpiScale` (2.0 on Retina) would render everything double size.

## Bugs worth remembering

Each of these was silent, and each now has a test named after its failure mode.

1. **`[^a-z]` under `(?i)`** folded after negation, re-admitting the excluded
   characters.
2. **Saving stopped working after the first preview** — live rules carry
   unencodable runtime scratch.
3. **Rule-table edits were never saved and never refreshed the preview.**
   `draw()` computed a `changed` flag and returned it; the caller dropped it.
   Marking dirty now happens inside the module that owns the edits, because
   "return a flag and trust the caller" is what failed.
4. **The preview showed a rule's primary colour**, not the colour each object
   would actually get — gradients were wrong and folder-inherited tracks were
   missing entirely.
5. **Apply Now could not clear the background loop's override marks**, and the
   first fix cleared the flag but not `applied`, so the next sweep undid it.
6. **`clear_unmatched` became a table** and `WhyThisColour` reported it with
   `x and 'ON' or 'OFF'` — a table is always truthy, so it always said ON.
7. **The test harness was silently dependent on the current directory** — it
   found the mocks through Lua's default `./?.lua`, so it only worked when
   invoked from inside `tests/`.
8. **The cold sweep's time budget measured the wrong loop.** It timed a loop
   that copied op references into a batch and then committed the batch
   unbudgeted — and 4 ms buys about fifteen thousand of those copies, so the
   entire queue went out in one tick and nothing was ever chunked. The budget
   now belongs to `commit()`, which spends it on the writes. **The mock hid
   this**: its clock advanced on every reading, so the test "a cold sweep really
   does queue work across ticks" passed for a reason that does not exist in
   REAPER. A mock that lies in the direction of the code being right is worse
   than no test, so it grew a `write_cost` that charges per write instead.
9. **`applied` was recorded before the write happened**, so a failed or
   discarded write left the cache holding a colour the object never had — which
   the next sweep read as the user's own choice and honoured for good.
10. **The cache grew for the life of the session.** Nothing dropped entries for
   deleted objects, and the position-based marker key added one per region
   moved. The cold sweep is the one pass that sees every object, so it prunes.
12. **The Options dialog closed itself on alt-tab, then blinked.** It was an
   ImGui popup. ImGui owns a popup's visibility — the doc says so outright, and
   names a click outside and Escape; losing focus does it too, which is what
   lost the dialog across an alt-tab. Nothing switches that off: the complete
   `PopupFlags_*`, `WindowFlags_*`, `FocusedFlags_*`, `ConfigFlags_*` and
   `ConfigVar_*` sets were read for a lever and there is none.

   Holding the state in `app.st.options_open` and re-`OpenPopup`-ing from it
   every frame (with `PopupFlags_NoReopen`) fixed the disappearance but not the
   **flicker it exposed**: on the first click elsewhere in REAPER the popup is
   closed and re-opened, and is not drawn again for several frames. That gap is
   inside ImGui's own reopen and a script cannot reach it. Two attempts to
   explain it by reasoning — a one-frame gap, then the `IsPopupOpen` gate — were
   both wrong, which is the lesson: this file's own rule is to measure, and the
   answer in the end was to delete the mechanism rather than time it.

   It is a `Begin` window now, with `NoCollapse | NoDocking | NoSavedSettings |
   TopMost` (and `NoResize` where the content sets the size). It first copied
   the popup's look with `NoTitleBar | NoMove`. Since the icon browser, all
   three dialogs share `gui/dialog.lua` and have a title bar with a close
   button, and they can be moved. Nothing closes a window behind your back, so
   there is nothing to re-open and nothing to blink. What the popup gave away free now has to be
   asked for, and each has a test:

   * **`TopMost`.** An earlier window version left it out, and the *dimmed* main
     window could be raised above the dialog, which reads as broken. This was
     the reason the window approach was rejected the first time round.
   * **`BeginDisabled` in `theme.push_content_dim`**, or the faded rule table
     behind stays clickable. `StyleVar_DisabledAlpha` is pinned to 1.0 there, or
     it multiplies into `StyleVar_Alpha` and the content fades to 0.18 instead
     of `DIM_CONTENT`.
   * **Escape**, by hand.
   * Not **dismissal by a click on the window behind**. It was copied from the
     popup and then dropped: the main window is dimmed and blocked anyway, and
     a stray click cost a dialog its state, such as the icon browser's search.
     It also had to be exempted from the resize grip, whose grab read as a
     click outside.

   The dialog is drawn from the frame loop *after* `ImGui.End`, so it sits
   outside the dim at full opacity. That means `GetWindowPos` has no window left
   to report, so `M.draw` memoizes the main window's geometry for it to centre
   on.

11. **A rule edit repainted the project on the next mouse click.** "Editing
   rules does not repaint the project" was true only until you clicked
   something: selection is project state, so a click on empty space moves the
   change counter, and the loop had thrown away everything it knew about the
   project the moment the rules were saved. The test that was supposed to pin
   this behaviour bumped the counter by hand and asserted the repaint, so it
   pinned the bug instead. It now asserts both halves: a bare counter bump
   changes nothing, a real object change takes the edit up everywhere.

## Editing rules does not repaint the project

Changing a rule's colour, pattern or options does **not** re-apply on its own,
even with the background loop running. Apply Now is the commit; the preview
shows what would happen in the meantime. This matches how every other edit in
the window behaves, so there is one rule to learn rather than two.

The loop's job is keeping the project in step with the *saved* rules as objects
change — not repainting while someone is still typing a pattern.

A rule change is **held**, not acted on. It drops the loop's cache and its
compiled matchers, but deliberately leaves the enumeration snapshots alone:
those describe what the *project* holds, and no rule edit can change that. The
edit is taken up by the first real object change — and taken up for the whole
project at once, so you never get some objects on the old rules and some on the
new.

Holding it that way is the difference between "does not repaint" and "repaints
the moment you touch anything". The loop's only trigger is
`GetProjectStateChangeCount`, and **selection is project state**: clicking empty
space in the arrange, or a track panel in the mixer, moves that counter without
changing a single object. Dropping the snapshots on a rule edit therefore meant
the very next click re-planned everything and repainted the project — which
reads as repainting at random, and is precisely what this section promises will
not happen. Reported from the field, and it had been true since the loop was
written. A rule edit invalidates the *answer*, not the *observation*.

**One exception, and it is not a new repaint.** A cold sweep is chunked across
ticks. If a rule change lands while one is still draining, the queued ops are
discarded — they were planned against the old rules — but part of that sweep has
already been written. Walking away there leaves the project genuinely
half-applied, with nothing scheduled to reconcile it: the symptom is "it just
stops recolouring and never resumes". So when in-flight work is dropped, and
only then, the loop forces a fresh sweep. Finishing a sweep already started is
not the same as starting one.

## Manual colours and rule ownership

With *reset when unmatched* on for a kind, the rules own that kind: a colour set
by hand on an unmatched object is removed on the next sweep. That is deliberate
— it is what makes "items always follow their track" a guarantee rather than a
tendency. Turn the option off for that kind to keep manual colours, and use
Clear for one-off resets.

One asymmetry is worth knowing. The background loop's override rule ("do not
fight a colour the user picked") applies to objects a rule *matches*, so
hand-colouring a matched item survives until it is renamed or Apply Now is
pressed. It does not apply to unmatched objects under *reset when unmatched*,
because the loop records "we wrote nothing" rather than "we wrote default", so
there is no baseline to compare a later manual change against. Apply Now
overrules in both cases.

### Undo reads as a hand-picked colour

With `auto_undo` off, the loop's writes are outside REAPER's undo history, so
undoing a user action restores colours the loop overwrote. The object's colour
then differs from `applied` under an unchanged name — indistinguishable from a
manual pick — and it is held until renamed or Apply Now. Pre-existing, but
invisible on the last step of a plain gradient, which always wants colour 2;
`short_ramps` made it visible, because that step now moves as the ramp
grows.

Considered and not built: remember the last few colours written per object and
treat a return to any of them as undo/redo. One remembered value is not enough
— several undos reach further back. It would have had to exclude the colour
from before the first write (a hand reset to default must stay an override)
and stay off under `auto_undo`, where undoing the loop's own write is a
deliberate request that the override is what honours. Documented instead;
Apply Now recovers.

## The window's buttons act on the open tab

Apply now, Selection and Clear change only the open tab's object type; the
Icons tab means icons. The preview already followed the tab, so a button that
wrote every kind did more than the window showed. The actions have no tab and
still cover everything.

**The whole project is still planned, and the ops are filtered.** An item's
colour can come from its track (FI, folder inheritance), so narrowing the
enumeration would change the colours. An item coloured through a track rule's
FI belongs to both tabs: the Tracks tab writes and clears it because the track
rule put it there, the Items tab because it is an item. Selection on Tracks
does not reach it -- a selection enumerates selected items, not a selected
track's items.

**Apply now's override reset is per tab.** It used to tell the background loop
to forget every hand-picked colour; from one tab that would let the loop repaint
the others' objects. Each kind has its own ExtState counter
(`override_rev_<kind>`), plus the unscoped one for `ApplyAll`. Separate keys
rather than one counter carrying the kind, so two bumps between ticks cannot
mask each other.

**The tab replaced the cursor context.** With a track and items both selected,
Selection used to pick whichever the user clicked last, the way REAPER's
"...depending on focus" actions do. `GetCursorContext()` was useless from a
script (always -1); `GetCursorContext2(true)` worked but went stale, so the
selection counts had to be checked first. The open tab answers the question
outright, and the focus code went with it.

### Regions and markers

Selection state is `B_UISEL` on `GetRegionOrMarkerInfo_Value`. There is no
`IsMarkerSelected` and no `CountSelectedMarkers`, which made it look absent --
found by reading the API table out of the REAPER binary, not from a guess.

Unselected markers are enumerated and flagged `context`, not skipped -- the same
guarantee tracks get. A gradient grouped into runs needs its neighbours, so
leaving them out would give a selected region a different colour from the one
Apply All gives it.

A build without the modern marker API cannot report selection, and there every
marker becomes context. Colouring all of them would be worse than colouring
none; the window says REAPER 7.62 is needed instead of "nothing is selected".

**A marker's identity is its GUID, not its position.** `EnumProjectMarkers3`
hands back no GUID, so the cache key was `index:position` — which made nudging a
region a *different object* as far as the loop was concerned. It forgot that the
colour had been picked by hand and painted over it, and leaked a cache entry per
move. `GetSetRegionOrMarkerInfo_String` exposes `"GUID"` (read-only) and that is
what a marker keeps across a move. The old key remains the fallback on a build
without it. The extra call per marker per scan is the obvious trade for the one
kind a project holds few enough of.

## Starting with REAPER

**ReaPack cannot edit `__startup.lua`.** It installs files from the index and has
no hook to change an existing one; shipping our own would overwrite the user's.
So `lib/startup.lua` adds a marked block itself, whenever the window or the
Toggle starts. Not recorded in the config: moving or deleting `__startup.lua` by
hand is normal in REAPER, and a flag would then be wrong.

**The block is `loadfile` + `pcall`, never a bare `dofile`.** An uninstall leaves
it behind; a missing file under `dofile` would raise and abort every entry after
ours. As written it is a silent no-op.

**The bootstrap loads its modules through a `require` of its own.**
`__startup.lua` is one Lua state shared by every entry, so the plain `require`
would leave our `package.path` and cached modules (`config`, `json`, ...)
behind: an earlier entry's `config` would be returned to us, and ours to a later
entry. Running the bootstrap as an action instead gives it a clean state, but
registers it in the Action list.

**The last state is a persisted ExtState (`active_last`), not config.** Writing
`config.json` on every toggle would rewrite the rule file and bump `config_rev`.

**The Toggle is the loop, with `set_action_options(3)`.** Without it, REAPER
ends a running script on a toolbar click (or prompts, depending on a remembered
choice), so the stop branch never runs, and `atexit` cannot tell a stop from
REAPER quitting -- measured: the main window, the project and the API are all
still valid in both cases. Flag 3 makes the click terminate the loop and then run
the script again, and that run records the stop. `atexit` therefore leaves the
token and heartbeat in place; both are session-only, so a quit leaves nothing to
misread. A fresh heartbeat is what marks the run as a stop: a token left by a
loop ended some other way is stale, and the click is a start. The earlier split
into a one-shot Toggle and a separate loop script worked too, but put the loop
in the Action list. Costs the REAPER 7.03 minimum.

**The bootstrap runs the Toggle as an action**, found by the named command ID
the Toggle records (numeric IDs of scripts can change between sessions),
because the Toggle has no start-only mode and `dofile` from `__startup.lua`
would run it without its command ID or relaunch options. Before the Toggle has ever run,
`AddRemoveReaScript` returns the ID ReaPack registered. `auto_boot` skips the SWS
conflict dialog on that launch.

**Nothing locks `__startup.lua`.** ReaScripts share one thread, so only an outside
editor can race the write; the file is re-read immediately before it.
