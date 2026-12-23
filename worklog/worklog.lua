-- A work log for Rex: a markdown file per day of what you did, filled in by a
-- headless Claude that sweeps your tools (GitHub, chat, tickets, issues) on a
-- schedule and on demand. Load it from init.lua:
--
--   require("worklog").setup{
--     key = "ctrl+space>g",             -- Claude: Sweep Work Log Now
--     watch_key = "ctrl+space>shift+l", -- Claude: Show Work Log
--     dir = "~/Documents/worklog",      -- one file per day, YYYY/YYYY-MM/YYYY-MM-DD.md
--     prompt = "/worklog sweep {date}", -- what to collect; {date}, {start}, {end}
--     tools = { "Bash(gh search:*)", "mcp__slack__search" },  -- allowed, read-only
--     kinds = { "Pull requests", "Reviews", "Support", "Chat", "Issues", "Notes" },
--     args = { every = 3600, hours = "8-18", model = "sonnet" },
--   }
--
-- The watcher runs in a "work log" session. Every `every` seconds within
-- `hours` (local time, weekdays unless weekends=true) it asks a headless
-- Claude, with only `tools` allowed, for everything you did today, as a list
-- of entries. Each entry has a kind (a section of the day's file), one line of
-- text, a link, and a key that names the item. Entries whose key is already in
-- the file are skipped, so a sweep only adds what's new, and lines you edit or
-- add yourself are kept. The previous workday gets one more sweep after its
-- `hours` end, to catch what happened late.
--
-- After a day's first sweep, each one covers only the time since the last
-- began (with 10 minutes of overlap), which keeps sweeps small.
--
-- With backfill=N, a workday among the last N that was never swept (the
-- watcher wasn't running) gets a whole-day sweep, oldest first.
--
-- "Claude: Sweep Work Log Now" (claude_worklog_sweep) asks the watcher to
-- sweep today now, or the whole of date=YYYY-MM-DD. "Claude: Show Work Log"
-- (claude_worklog_watch) switches to the watcher, starting it if needed.
--
-- Summaries aren't part of this module: they're a Claude session reading the
-- files, for example a launch.lua investigation template.

local HOME = os.getenv("HOME") or ""
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
local STATE_FILE = STATE_DIR .. "/worklog.json"
local TRIGGER = STATE_DIR .. "/worklog-sweep-now"
local TAB = "worklog"

local function expand(path)
  if path == "~" then return HOME end
  return (path:gsub("^~/", HOME .. "/"))
end

-- Loaded from init.lua --------------------------------------------------------

if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local opts = { key = nil, watch_key = nil, dir = "~/Documents/worklog", prompt = nil,
                 tools = {}, kinds = {}, args = {}, label = "work log" }
  local KNOWN = { key = true, watch_key = true, dir = true, prompt = true, tools = true,
                  kinds = true, args = true, label = true }

  local function shell_quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

  local function session_with_tab(label)
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        if w.label == label then return s.session_id end
      end
    end
  end

  local function ensure_watcher()
    local existing = session_with_tab(TAB)
    if existing then return existing end
    if not opts.prompt then error("worklog.setup needs `prompt`: what the sweep collects", 0) end
    local args = { dir = expand(opts.dir), prompt = opts.prompt,
                   tools = table.concat(opts.tools, ","), kinds = table.concat(opts.kinds, ",") }
    for k, v in pairs(opts.args) do args[k] = v end
    if type(args.path) == "table" then args.path = table.concat(args.path, ":") end
    if opts.key then args.sweep_key = opts.key:gsub(">", " ") end
    local names = {}
    for k in pairs(args) do names[#names + 1] = k end
    table.sort(names)
    local line = "rex do " .. shell_quote(SCRIPT)
    for _, k in ipairs(names) do line = line .. " " .. shell_quote(k .. "=" .. tostring(args[k])) end
    local s, err = rex.call("session.create", {
      label = opts.label,
      initial_windows = { { window_label = TAB, layout = { block = {
        flavor = "com.superlogical.terminal.shell", label = TAB,
        options = { cwd = HOME, initial_input = line .. "\r" } } } } },
    })
    if s == nil then error(err, 0) end
    return s.session_id
  end

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  rex.action{
    name = "claude_worklog_watch",
    title = "Claude: Show Work Log",
    description = "Switch to the work log watcher, starting it if needed.",
    category = "Claude",
    run = function(ctx)
      local session_id = ensure_watcher()
      show(ctx, session_id)
      return { session_id = session_id }
    end,
  }

  rex.action{
    name = "claude_worklog_sweep",
    title = "Claude: Sweep Work Log Now",
    description = "Ask the work log watcher to collect what you did today (or date=YYYY-MM-DD) now.",
    category = "Claude",
    args = {
      date = "string?",   -- YYYY-MM-DD; default today
      full = "boolean?",   -- the whole day, not only since the last sweep (always, with date)
    },
    run = function(ctx, args)
      local date = args.date or os.date("%Y-%m-%d")
      local y, m, d = date:match("^(%d%d%d%d)%-(%d%d)%-(%d%d)$")
      local noon = y and os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 12 }
      if not (noon and os.date("%Y-%m-%d", noon) == date) then error("date is a real day, YYYY-MM-DD", 0) end
      local session_id = ensure_watcher()
      rex.exec{ "mkdir", "-p", STATE_DIR }
      local f = io.open(TRIGGER, "a")
      if f == nil then error("can't write " .. TRIGGER, 0) end
      -- A date always means the whole day.
      local full = args.full == true or args.date ~= nil
      f:write(date .. (full and " full" or "") .. "\n")
      f:close()
      return { session_id = session_id, date = date, queued = true }
    end,
  }

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("worklog.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    if type(opts.tools) ~= "table" then error("worklog.setup: tools is a list of allowed tools", 2) end
    if type(opts.kinds) ~= "table" then error("worklog.setup: kinds is a list of section names", 2) end
    if opts.key then rex.bind(opts.key, "claude_worklog_sweep") end
    if opts.watch_key then rex.bind(opts.watch_key, "claude_worklog_watch") end
    return M
  end

  return M
end

-- Running as a script ---------------------------------------------------------

local dir = rex.args.dir and expand(rex.args.dir)
local template = rex.args.prompt
if not dir or not template then error("give dir=<folder> and prompt=<what to collect>", 0) end
local every = tonumber(rex.args.every) or 3600
local model = rex.args.model or "sonnet"
local weekends = rex.args.weekends == true or rex.args.weekends == "true"
local first_hour, last_hour = tostring(rex.args.hours or "8-18"):match("^(%d+)%-(%d+)$")
first_hour, last_hour = tonumber(first_hour) or 8, tonumber(last_hour) or 18
local sweep_key = rex.args.sweep_key
local backfill = tonumber(rex.args.backfill) or 0

local tools = {}
for t in tostring(rex.args.tools or ""):gmatch("[^,]+") do tools[#tools + 1] = t end
local kinds = {}
for k in tostring(rex.args.kinds or ""):gmatch("[^,]+") do kinds[#kinds + 1] = k end

local PATH
do
  local dirs = {}
  for d in tostring(rex.args.path or ""):gmatch("[^:]+") do dirs[#dirs + 1] = expand(d) end
  for _, d in ipairs{ "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
      HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" } do
    dirs[#dirs + 1] = d
  end
  PATH = table.concat(dirs, ":")
end

-- Dates -------------------------------------------------------------------------

local function day_start(date)   -- "YYYY-MM-DD" -> local midnight, seconds
  local y, m, d = date:match("^(%d+)-(%d+)-(%d+)$")
  return os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d), hour = 0 }
end
-- The next local midnight: by the calendar, so a 23- or 25-hour day (daylight
-- saving time changes) still ends at midnight.
local function day_end(date)
  local y, m, d = date:match("^(%d+)-(%d+)-(%d+)$")
  return os.time{ year = tonumber(y), month = tonumber(m), day = tonumber(d) + 1, hour = 0 }
end
local function utc(t) return os.date("!%Y-%m-%dT%H:%M:%SZ", t) end
local function workday(t)
  local wd = tonumber(os.date("%w", t))
  return weekends or (wd ~= 0 and wd ~= 6)
end
-- The workday before today's date.
local function previous_workday()
  local t = day_start(os.date("%Y-%m-%d")) - 12 * 3600
  for _ = 1, 7 do
    if workday(t) then return os.date("%Y-%m-%d", t) end
    t = t - 86400
  end
end

-- The last n workdays before today, oldest first.
local function recent_workdays(n)
  local list, t = {}, day_start(os.date("%Y-%m-%d")) - 12 * 3600
  for _ = 1, n * 2 + 7 do
    if #list >= n then break end
    if workday(t) then table.insert(list, 1, os.date("%Y-%m-%d", t)) end
    t = t - 86400
  end
  return list
end

-- Only the newest watcher runs. It claims this file at start, and one that's been
-- replaced (its pane closing, a new one started) stops at its next check,
-- so two never write the day's file at once.
local OWNER_FILE = STATE_DIR .. "/worklog.owner"
local owner = (rex.block_id or "") .. " " .. os.time() .. " " .. tostring({}):match("%x+$")
rex.exec{ "mkdir", "-p", STATE_DIR }
do
  local f = assert(io.open(OWNER_FILE, "w"))
  f:write(owner .. "\n")
  f:close()
end
local function stop_if_replaced()
  local f = io.open(OWNER_FILE, "r")
  if f == nil then return end
  local claim = f:read("*l")
  f:close()
  if claim == nil or claim == owner then return end
  io.write("\27[H\27[JA newer work log is running, so this one stopped.\n")
  io.flush()
  rex.stop(0)
end

-- State: when each date was last swept, and the last sweep's result ------------

local state = { swept = {} }
do
  local f = io.open(STATE_FILE, "r")
  if f then
    local ok, v = pcall(rex.json.decode, f:read("*a"))
    f:close()
    if ok and type(v) == "table" then state = v; state.swept = state.swept or {} end
  end
end
local function save_state()
  rex.exec{ "mkdir", "-p", STATE_DIR }
  local f = io.open(STATE_FILE .. ".tmp", "w")
  if f == nil then return end
  f:write(rex.json.encode(state))
  f:close()
  os.rename(STATE_FILE .. ".tmp", STATE_FILE)
end

-- The day's file ---------------------------------------------------------------

-- <dir>/YYYY/YYYY-MM/YYYY-MM-DD.md.
local function day_path(date)
  return dir .. "/" .. date:sub(1, 4) .. "/" .. date:sub(1, 7) .. "/" .. date .. ".md"
end

-- Day files at <dir>/YYYY-MM-DD.md, where earlier versions wrote them, move to
-- their folders once, at start. One already there is left alone.
rex.exec{ "sh", "-c", [[
  cd "$1" 2>/dev/null || exit 0
  for f in [0-9][0-9][0-9][0-9]-[0-9][0-9]-[0-9][0-9].md; do
    [ -f "$f" ] || continue
    d="${f%%.md}"; to="${d%%-*}/${d%%-*}-$(echo "$d" | cut -d- -f2)"
    mkdir -p "$to" && [ ! -e "$to/$f" ] && mv "$f" "$to/$f"
  done
  exit 0]], "sh", dir }

local function read_lines(path)
  local f = io.open(path, "r")
  if f == nil then return nil end
  local lines = {}
  for line in (f:read("*a") .. "\n"):gmatch("([^\n]*)\n") do lines[#lines + 1] = line end
  f:close()
  while #lines > 0 and lines[#lines] == "" do table.remove(lines) end
  return lines
end

local function kind_rank(kind)
  for i, k in ipairs(kinds) do if k == kind then return i end end
  return #kinds + 1
end

-- Add entries to the date's file; returns how many were new.
local function add_entries(date, entries)
  local lines = read_lines(day_path(date))
  if lines == nil then lines = { "# " .. os.date("%A, %B %d, %Y", day_start(date) + 12 * 3600) } end
  local keys = {}
  for _, l in ipairs(lines) do
    local k = l:match("<!%-%- (.-) %-%->%s*$")
    if k then keys[k] = true end
  end
  local added = 0
  for _, e in ipairs(entries) do
    local key = tostring(e.key or ""):gsub("%s+", " ")
    local text = tostring(e.text or ""):gsub("%s+", " ")
    if key ~= "" and text ~= "" and not keys[key] then
      keys[key] = true
      added = added + 1
      local kind = tostring(e.kind or "Notes"):gsub("%s+", " ")
      -- A link the text doesn't already hold goes at the end.
      local url = type(e.url) == "string" and e.url ~= "" and e.url or nil
      if url and not text:find("](" .. url .. ")", 1, true) then
        text = text .. " · [link](" .. url .. ")"
      end
      local bullet = "- " .. text .. " <!-- " .. key .. " -->"
      -- Find the kind's section: its heading, and where it ends.
      local head, stop
      for i, l in ipairs(lines) do
        if head == nil and l == "## " .. kind then head = i
        elseif head and l:match("^## ") then stop = i; break end
      end
      if head then
        local at = (stop or (#lines + 1)) - 1
        while at > head and lines[at] == "" do at = at - 1 end
        if at == head then
          -- An empty section: keep a blank line under its heading.
          table.insert(lines, at + 1, "")
          at = at + 1
        end
        table.insert(lines, at + 1, bullet)
        if stop and lines[at + 2] ~= "" then table.insert(lines, at + 2, "") end
      else
        -- A new section, placed by the order of `kinds`.
        local at = #lines + 1
        for i, l in ipairs(lines) do
          local other = l:match("^## (.+)$")
          if other and kind_rank(other) > kind_rank(kind) then at = i; break end
        end
        local block = { "## " .. kind, "", bullet, "" }
        if at > #lines then
          table.insert(lines, "")
          at = #lines + 1
          block[4] = nil
        end
        for j = #block, 1, -1 do table.insert(lines, at, block[j]) end
      end
    end
  end
  if added > 0 then
    local path = day_path(date)
    rex.exec{ "mkdir", "-p", (path:match("^(.*)/")) }
    local f = io.open(path .. ".tmp", "w")
    if f then
      f:write(table.concat(lines, "\n") .. "\n")
      f:close()
      os.rename(path .. ".tmp", path)
    end
  end
  return added
end

-- The sweep ---------------------------------------------------------------------

local SCHEMA = rex.json.encode({
  type = "object", required = { "sources", "entries" },
  properties = {
    sources = { type = "array", items = {
      type = "object", required = { "name", "items", "error" },
      properties = {
        name = { type = "string" }, items = { type = "integer" },
        error = { type = { "string", "null" } },
      },
    } },
    entries = { type = "array", items = {
      type = "object", required = { "kind", "text", "url", "key" },
      properties = {
        kind = { type = "string" }, text = { type = "string" },
        url = { type = { "string", "null" } }, key = { type = "string" },
      },
    } },
  },
})

-- Sweep `date` from `from` (a time within it) to the day's end.
local function sweep(date, from)
  local finish = day_end(date)
  local prompt = template:gsub("{(%w+)}", function(k)
    if k == "date" then return date end
    if k == "start" then return utc(from) end
    if k == "end" then return utc(finish) end
  end) .. "\n\n" .. table.concat({
    "Read only: change nothing anywhere.",
    "The window is " .. utc(from) .. " to " .. utc(finish) .. " (the day " .. date .. " runs from "
      .. utc(day_start(date)) .. "). Return every item in the window, including ones an earlier"
      .. " sweep may have returned: the caller skips duplicates.",
    "Each entry: kind (" .. (#kinds > 0 and ("one of: " .. table.concat(kinds, ", ")) or "a short section name")
      .. "), text (one line, past tense: what was done and how it ended, with the item's"
      .. " reference as a markdown link to its url, such as \"Reviewed [owner/repo#123](https://...)"
      .. " (title): approved\"), url (the item's link, or null), and key (a stable ID for the item, the same on every sweep, such as \"github-review:owner/repo#123\").",
    "Check every source your instructions name, however short the window. In \"sources\", list"
      .. " each one: its short name, how many entries it gave, and an error (null if none).",
  }, "\n")
  local argv = { "claude", "-p", "--model", model, "--output-format", "json",
    "--no-session-persistence", "--settings", '{"disableAllHooks":true}' }
  -- dontAsk denies every tool that isn't in `tools`. Without it, the run takes the
  -- permission mode of your settings, where allowedTools may only skip a question.
  argv[#argv + 1] = "--permission-mode"; argv[#argv + 1] = "dontAsk"
  if #tools > 0 then argv[#argv + 1] = "--allowedTools"; argv[#argv + 1] = table.concat(tools, ",") end
  for _, a in ipairs{ "--json-schema", SCHEMA, "--", prompt } do argv[#argv + 1] = a end
  local r, err = rex.exec(argv, { timeout = 900, env = { PATH = PATH, REX_SESSION = false, REX_BLOCK = false } })
  if r == nil then return nil, err end
  local ok, out = pcall(rex.json.decode, r.stdout)
  if not (r.ok and ok and out and not out.is_error and out.structured_output) then
    return nil, (ok and out and out.result) or r.stderr
  end
  return out.structured_output, out.total_cost_usd
end

-- A time as people say it, in local time: "5:19pm", or "5:19pm MST" with zone.
local function clock(t, zone)
  local h = tonumber(os.date("%H", t))
  local s = ((h % 12 == 0) and 12 or h % 12) .. os.date(":%M", t) .. (h < 12 and "am" or "pm")
  return zone and (s .. " " .. os.date("%Z", t)) or s
end
-- Terminal UI ----------------------------------------------------------------

local C = { reset = "\27[0m", bold = "\27[1m", dim = "\27[2m", reverse = "\27[7m",
  red = "\27[31m", green = "\27[32m", yellow = "\27[33m", blue = "\27[34m",
  magenta = "\27[35m", cyan = "\27[36m" }
local function paint(style, s) return style .. s .. C.reset end
local CHAR = "[%z\1-\127\194-\244][\128-\191]*"
local function len(s) local n = 0; for _ in s:gmatch(CHAR) do n = n + 1 end; return n end
local function vlen(s) return len((s:gsub("\27%[[%d;]*m", ""):gsub("\27%]8;;[^\7]*\7", ""))) end
local function fit(s, n)
  if len(s) <= n then return s end
  if n < 2 then return "" end
  local out, i = {}, 0
  for ch in s:gmatch(CHAR) do
    i = i + 1
    if i >= n then break end
    out[#out + 1] = ch
  end
  return table.concat(out) .. "…"
end
local function spread(left, right, w)
  return left .. string.rep(" ", math.max(w - vlen(left) - vlen(right), 1)) .. right
end
-- A path as a file:// URL, and with the home folder shown as ~.
local function file_url(path)
  return "file://" .. path:gsub("[^%w/._~-]", function(c) return string.format("%%%02X", c:byte()) end)
end
local function tilde(path)
  if path:sub(1, #HOME + 1) == HOME .. "/" then return "~" .. path:sub(#HOME + 1) end
  return path
end
-- An OSC 8 hyperlink: the terminal opens `url` on a click.
local function link(url, text) return "\27]8;;" .. url .. "\7" .. text .. "\27]8;;\7" end
-- A markdown line with its [text](url) links made clickable, cut to n
-- visible characters.
local function md_line(s, n)
  local out, room, pos = {}, n, 1
  local function put(text, url)
    if room <= 0 then return end
    local shown = len(text) > room and fit(text, room) or text
    room = room - len(shown)
    out[#out + 1] = url and link(url, paint(C.blue, shown)) or shown
  end
  while pos <= #s do
    local a, b, text, url = s:find("%[([^%]]-)%]%((%S-)%)", pos)
    if a == nil then put(s:sub(pos)); break end
    if a > pos then put(s:sub(pos, a - 1)) end
    put(text, url)
    pos = b + 1
  end
  return table.concat(out)
end
local function keycap(k) return paint(C.reverse .. C.bold, " " .. k .. " ") end
local function size()
  local r = rex.block_id and rex.block.call("com.superlogical.terminal", "size", { block_id = rex.block_id })
  return math.max(((r and r.columns) or 100) - 1, 40), (r and r.rows) or 40
end
local function draw(lines, h)
  local shown = {}
  for i = 1, math.min(#lines, h) do shown[i] = lines[i] .. "\27[K" end
  io.write("\27[H" .. table.concat(shown, "\r\n") .. "\27[J\27[3J")
  io.flush()
end
local function box(out, w, title, right, body)
  local head = "╭─ " .. title .. " "
  local tail = right and (" " .. right .. " ─╮") or "─╮"
  out[#out + 1] = paint(C.dim, "╭─ ") .. paint(C.bold .. C.cyan, title)
    .. paint(C.dim, " " .. string.rep("─", math.max(w - len(head) - len(tail), 0)) .. tail)
  for _, text in ipairs(body) do
    out[#out + 1] = paint(C.dim, "│ ") .. text
      .. string.rep(" ", math.max(w - 4 - vlen(text), 0)) .. paint(C.dim, " │")
  end
  out[#out + 1] = paint(C.dim, "╰" .. string.rep("─", w - 2) .. "╯")
end

local busy = nil
local events = {}
local function event(msg)
  events[#events + 1] = clock(os.time()) .. "  " .. msg
  while #events > 6 do table.remove(events, 1) end
end

local function next_sweep()
  local today = os.date("%Y-%m-%d")
  local last = state.swept[today] or 0
  local t = math.max(last + every, os.time())
  local hour = tonumber(os.date("%H", t))
  if not workday(t) or hour >= last_hour then return "tomorrow" end
  if hour < first_hour then return clock(day_start(os.date("%Y-%m-%d")) + first_hour * 3600, true) end
  return clock(t, true)
end

local function render()
  local w, h = size()
  local out = {}
  local today = os.date("%Y-%m-%d")
  local lines = read_lines(day_path(today)) or {}
  local count = 0
  for _, l in ipairs(lines) do if l:match("^%- ") then count = count + 1 end end
  local last = state.last or {}
  local status = busy and paint(C.cyan, "⟳ " .. busy)
    or (last.error and paint(C.red, "✗ last sweep failed"))
    or paint(C.dim, "next sweep " .. next_sweep())
  box(out, w, "WORK LOG", state.swept[today] and ("today swept " .. clock(state.swept[today], true)) or nil, {
    spread(paint(C.bold, count .. (count == 1 and " entry" or " entries")) .. paint(C.dim, " today"), status, w - 4),
    -- The key that sweeps now, when one is bound; otherwise it's in the palette.
    spread(sweep_key and (keycap(sweep_key) .. paint(C.dim, "  sweep now")) or "",
      last.cost and paint(C.dim, string.format("last sweep $%.2f, %d new", last.cost, last.added or 0)) or "", w - 4),
    -- Today's file and the folder, as links that open them.
    paint(C.blue, "↗ ") .. link(file_url(day_path(today)), paint(C.blue, fit(tilde(day_path(today)), w - 16)))
      .. paint(C.dim, " · ") .. link(file_url(dir), paint(C.blue, "folder")),
  })
  if last.error then out[#out + 1] = paint(C.red, "  " .. fit((last.error:gsub("%c", " ")), w - 2)) end
  if last.sources and #last.sources > 0 then
    local parts = {}
    for _, src in ipairs(last.sources) do
      parts[#parts + 1] = src.error and paint(C.red, "✗ " .. src.name)
        or paint(C.dim, src.name .. " " .. tostring(src.items))
    end
    out[#out + 1] = paint(C.dim, "  last sweep: ") .. table.concat(parts, paint(C.dim, " · "))
    for _, src in ipairs(last.sources) do
      if src.error then
        out[#out + 1] = paint(C.red, "  " .. fit((tostring(src.name) .. ": " .. tostring(src.error)):gsub("%c", " "), w - 2))
      end
    end
  end
  out[#out + 1] = ""
  for _, l in ipairs(lines) do
    if #out >= h - #events - 2 then break end
    local heading = l:match("^## (.+)$")
    if heading then out[#out + 1] = paint(C.bold .. C.yellow, heading)
    elseif l:match("^%- ") then
      local text = l:gsub("%s*<!%-%-.-%-%->%s*$", ""):gsub("^%- ", "")
      out[#out + 1] = "  • " .. md_line(text, w - 4)
    elseif l:match("^# ") then out[#out + 1] = paint(C.bold, l:sub(3))
    end
  end
  if #events > 0 then
    out[#out + 1] = ""
    for _, e in ipairs(events) do out[#out + 1] = paint(C.dim, fit(e, w)) end
  end
  draw(out, h)
end

-- Report a program status record (OSC 7501), so Rex shows the watcher's
-- state. Text is stripped of control characters, which the protocol refuses.
local B64 = "ABCDEFGHIJKLMNOPQRSTUVWXYZabcdefghijklmnopqrstuvwxyz0123456789+/"
local function b64(s)
  return ((s:gsub(".", function(c)
    local b, bits = c:byte(), ""
    for i = 8, 1, -1 do bits = bits .. (b % 2 ^ i - b % 2 ^ (i - 1) > 0 and "1" or "0") end
    return bits
  end) .. "0000"):gsub("%d%d%d?%d?%d?%d?", function(x)
    if #x < 6 then return "" end
    local n = 0
    for i = 1, 6 do n = n + (x:sub(i, i) == "1" and 2 ^ (6 - i) or 0) end
    return B64:sub(n + 1, n + 1)
  end) .. ({ "", "==", "=" })[#s % 3 + 1])
end
local function report(st, msg)
  io.write("\27]7501;state=" .. st .. ":app=worklog:msg=" .. b64(msg:gsub("%c", " "):sub(1, 1500)) .. "\7")
  io.flush()
end

-- A sweep covers the time since the day's last one began, less 10 minutes of
-- overlap, or the whole day when `full` or the first time.
local function run_sweep(date, full)
  local began = os.time()
  local from = day_start(date)
  if not full and state.swept[date] then from = math.max(from, state.swept[date] - 600) end
  if from >= day_end(date) then
    -- Its last sweep began after it ended: nothing new to find.
    event("· " .. date .. ": already swept after it ended")
    render()
    return
  end
  busy = "sweeping " .. date .. (from > day_start(date) and (" since " .. clock(from)) or "") .. "…"
  report("working", "Sweeping " .. date)
  render()
  local result, cost = sweep(date, from)
  -- A sweep takes minutes. One replaced meanwhile writes nothing: the new
  -- watcher sweeps the same time again.
  stop_if_replaced()
  busy = nil
  if result == nil then
    state.last = { at = os.time(), date = date, error = tostring(cost) }
    event("✗ " .. date .. " sweep failed")
    report("error", "Work log sweep failed; see the terminal")
  else
    local entries = result.entries or {}
    local added = add_entries(date, entries)
    state.swept[date] = began
    state.last = { at = os.time(), date = date, cost = tonumber(cost), added = added,
                   sources = result.sources }
    event((added > 0 and "✦ " or "· ") .. date
      .. (from > day_start(date) and (" since " .. clock(from)) or " (whole day)")
      .. ": " .. added .. " new of " .. #entries)
    report("idle", "Work log: swept " .. date .. ", " .. added .. " new")
  end
  save_state()
  render()
end

-- Every 15 seconds: sweep what's due. Today, every `every` seconds within hours;
-- the previous workday once after its hours ended; dates asked for by the
-- sweep-now action.
local function tick()
  stop_if_replaced()
  if busy then return end
  local f = io.open(TRIGGER, "r")
  if f then
    local asked = {}
    for line in f:read("*a"):gmatch("[^\n]+") do
      local d, full = line:match("^(%d%d%d%d%-%d%d%-%d%d)%s*(%a*)")
      if d then asked[d] = asked[d] or full == "full" end
    end
    f:close()
    os.remove(TRIGGER)
    for d, full in pairs(asked) do run_sweep(d, full) end
    return
  end
  local now = os.time()
  -- After a failed sweep, wait 15 minutes before an automatic one.
  if state.last and state.last.error and now - (state.last.at or 0) < 900 then return end
  local today = os.date("%Y-%m-%d")
  local hour = tonumber(os.date("%H"))
  local prev = previous_workday()
  -- A previous workday whose sweep failed within the hour waits, so today's
  -- sweeps go on meanwhile.
  local prev_failed = state.last and state.last.error and state.last.date == prev
    and now - (state.last.at or 0) < 3600
  if prev and not prev_failed and (state.swept[prev] or 0) < day_start(prev) + last_hour * 3600 then
    run_sweep(prev)
  elseif workday(now) and hour >= first_hour and hour < last_hour
      and now - (state.swept[today] or 0) >= every then
    run_sweep(today)
  else
    -- A recent workday that was never swept (the watcher wasn't running):
    -- sweep the whole of it, oldest first, one per tick.
    for _, d in ipairs(recent_workdays(backfill)) do
      if not state.swept[d] then run_sweep(d, true); break end
    end
  end
end

rex.after(0.5, function() render(); tick() end)
rex.every(15, function() tick(); render() end)
