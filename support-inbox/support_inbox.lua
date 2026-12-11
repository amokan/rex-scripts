-- A support inbox for Rex: the Front tickets in a shared inbox that are still
-- open or waiting. Load it from init.lua:
--
--   require("support_inbox").setup{
--     key = "ctrl+space>s",                 -- Claude: Pick Support Tickets…
--     watch_key = "ctrl+space>shift+s",     -- Claude: Show Support Inbox
--     inbox = "inb_xxxx",                   -- the Front inbox to watch
--     workspace = "support",                -- launch.lua workspace for tickets
--     prompts = {                           -- {ticket} and {conversation} are filled in
--       { title = "Look into it", prompt = "Look at Front ticket `{ticket}`." },
--     },
--     args = { every = 900 },               -- the watcher's arguments, below
--   }
--
-- "Claude: Pick Support Tickets…" (claude_support_inbox) starts the watcher in
-- a "support inbox" session if it isn't running, then lists the tickets it last
-- saw, those that need you first. Tick some, pick a prompt, and start or stage
-- a Claude session for each (through launch.lua's claude_launch, so a ticket
-- that already has a session goes back to it).
-- "Claude: Show Support Inbox" (claude_support_inbox_watch) switches to the
-- watcher.
--
-- Rex can't call MCP servers, so the watcher asks a headless Claude, with only
-- Front's read tools allowed, to list the inbox's tickets through the Front MCP
-- connector. Each check lists the inbox's conversations by ticket status, one
-- search per open or waiting status, so it finds every such ticket however
-- old, including those Front rules archived, and replaces the saved list.
--
-- A ticket "needs you" when its ticket status category is "open" and it's
-- assigned to you or to nobody. It's then a "blocked" status item in the
-- watcher's terminal; other open and waiting tickets are "idle" items.
--
-- Watcher arguments (rex do ./support_inbox.lua inbox=inb_xxxx every=900):
--   inbox       the Front inbox ID (required)
--   every       seconds between checks (default 900)
--   model       the model for the checks (default haiku)
--   front_host  the host in ticket links (default app.frontapp.com); a Front
--               workspace's own, such as acme.frontapp.com, opens it directly
--   front_mcp   the Front MCP server's name in Claude Code's tool names,
--               mcp__<name>__<tool> (default claude_ai_Front_MCP, the claude.ai
--               connector "Front MCP")
--   highlight   a Lua pattern; ticket statuses whose lower-case name it matches
--               get their own color, e.g. highlight=fix
--   path        folders to search for claude before the usual ones,
--               <dir>[:<dir>...] (in init.lua, a string or a list)
--   export_command
--               the program that runs a ticket's export, such as
--               export.sh. A running process of it (or a script by that
--               name that an interpreter runs) whose command line holds the
--               ticket's ID marks the ticket "export running", with the last
--               line of the process's output file when it writes to one.
--
-- Needs Claude Code signed in with the Front connector, and a state folder at
-- ~/.local/state/rex-workflows (made if missing).

local HOME = os.getenv("HOME") or ""
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
local STATE_FILE = STATE_DIR .. "/support-inbox.json"

local function read_state()
  local f = io.open(STATE_FILE, "r")
  if not f then return nil end
  local text = f:read("*a")
  f:close()
  return rex.json.decode(text)
end

-- Open tickets assigned to you or nobody need you; the rest are for reference.
local function needs_me(t, me)
  return t.category == "open" and (t.assignee == nil or t.assignee == me)
end

-- Loaded from init.lua --------------------------------------------------------

if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local TAB = "support-inbox"
  local opts = { key = nil, watch_key = nil, inbox = nil, workspace = nil,
                 prompts = {}, args = {}, label = "support inbox" }
  local KNOWN = { key = true, watch_key = true, inbox = true, workspace = true,
                  prompts = true, args = true, label = true }

  local function shell_quote(s)
    return "'" .. s:gsub("'", "'\\''") .. "'"
  end

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  -- The session with a tab, or a pane, labelled label. The watcher's pane
  -- keeps its label in the combined inbox (inbox.lua), where the tab is shared.
  local function session_with_tab(label)
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        if w.label == label then return s.session_id end
        for _, layer in ipairs(w.layers or {}) do
          for _, b in ipairs(layer.blocks or {}) do
            if b.label == label then return s.session_id end
          end
        end
      end
    end
  end

  -- The watcher's pane, for session.create or session.new_split.
  local function watcher_block()
    if not opts.inbox then error("support_inbox.setup needs `inbox`, a Front inbox ID", 0) end
    if not opts.workspace then error("support_inbox.setup needs `workspace`, a launch workspace", 0) end
    local args = { inbox = opts.inbox }
    for k, v in pairs(opts.args) do args[k] = v end
    if type(args.path) == "table" then args.path = table.concat(args.path, ":") end
    -- So the watcher can say which key acts on what it lists.
    if opts.key then args.picker_key = opts.key:gsub(">", " ") end
    args.workspace = opts.workspace
    local names = {}
    for k in pairs(args) do names[#names + 1] = k end
    table.sort(names)
    local line = "rex do " .. shell_quote(SCRIPT)
    for _, k in ipairs(names) do line = line .. " " .. shell_quote(k .. "=" .. tostring(args[k])) end
    return { flavor = "com.superlogical.terminal.shell", label = TAB,
             options = { cwd = HOME, initial_input = line .. "\r" } }
  end

  local function ensure_watcher()
    local existing = session_with_tab(TAB)
    if existing then return existing end
    local s, err = rex.call("session.create", {
      label = opts.label,
      initial_windows = { { window_label = TAB, layout = { block = watcher_block() } } },
    })
    if s == nil then error(err, 0) end
    return s.session_id
  end

  local function fill(template, t)
    return (template:gsub("{([%w_]+)}", function(k) return t[k] or "{" .. k .. "}" end))
  end

  rex.action{
    name = "claude_support_inbox_watch",
    title = "Claude: Show Support Inbox",
    description = "Switch to the support inbox watcher, starting it if needed.",
    category = "Claude",
    run = function(ctx)
      local session_id = ensure_watcher()
      show(ctx, session_id)
      return { session_id = session_id }
    end,
  }

  rex.action{
    name = "claude_support_inbox",
    title = "Claude: Pick Support Tickets…",
    description = "Pick open support tickets, then start or stage a Claude session for each.",
    category = "Claude",
    args = {
      tickets = "array?",    -- ticket IDs, skipping the ticket picker
      prompt = "integer?",   -- which of `prompts`, skipping that picker
      stage = "boolean?",    -- type the prompt without sending it
      dry_run = "boolean?",  -- only list the tickets
    },
    run = function(ctx, args)
      if not opts.workspace then error("support_inbox.setup needs `workspace`, a launch workspace", 0) end
      ensure_watcher()
      local state = read_state()
      if state == nil then
        error("the support inbox hasn't finished its first check yet; try again in a minute", 0)
      end
      local by_id, list = {}, {}
      for _, t in ipairs(state.tickets or {}) do
        by_id[t.ticket] = t
        list[#list + 1] = t
      end
      table.sort(list, function(a, b)
        local na, nb = needs_me(a, state.me), needs_me(b, state.me)
        if na ~= nb then return na end
        return a.updated_at > b.updated_at
      end)

      local chosen = args.tickets
      if chosen == nil then
        local items = {}
        for _, t in ipairs(list) do
          items[#items + 1] = {
            id = t.ticket, title = t.subject, icon = needs_me(t, state.me) and "person" or "clock",
            subtitle = t.ticket .. " · " .. t.status .. " · " .. (t.assignee or "unassigned"),
            detail = session_with_tab(opts.workspace .. " " .. t.ticket) and "session open" or nil,
          }
        end
        if args.dry_run then return { checked_at = state.checked_at, tickets = items } end
        if #items == 0 then return { tickets = 0 } end
        chosen = rex.ui.pick{
          title = "Support tickets (checked " .. (state.checked_at_local or state.checked_at) .. ")",
          placeholder = "Filter", items = items, multiple = true, confirm = "Next",
        }
        if chosen == nil or #chosen == 0 then return end
      end

      local index, stage = args.prompt, args.stage == true
      if index == nil then
        local items = {}
        for i, p in ipairs(opts.prompts) do
          items[#items + 1] = { id = tostring(i), title = p.title }
        end
        local id = rex.ui.pick{ title = #chosen .. (#chosen == 1 and " ticket" or " tickets"), items = items }
        if id == nil then return end
        index = tonumber(id)
        local mode = rex.ui.pick{
          title = opts.prompts[index].title,
          items = {
            { id = "start", title = "Start now", icon = "terminal",
              subtitle = "Claude starts on each ticket" },
            { id = "stage", title = "Stage them", icon = "clock",
              subtitle = "Each session waits with the prompt typed; press Return to send" },
          },
        }
        if mode == nil then return end
        stage = mode == "stage"
      end
      local template = opts.prompts[index]
      if template == nil then error("no prompt " .. tostring(index), 0) end

      local opened = {}
      for _, id in ipairs(chosen) do
        local t = by_id[id] or { ticket = id }
        local r, err = rex.invoke("claude_launch", {
          workspace = opts.workspace, item = t.ticket,
          prompt = fill(template.prompt, t), send = not stage,
        })
        opened[#opened + 1] = { ticket = t.ticket, session_id = r and r.session_id,
          existing = r and r.existing, error = err }
      end
      return { stage = stage, opened = opened }
    end,
  }

  -- For the combined inbox (inbox.lua).
  M.TAB = TAB
  M.watcher_block = watcher_block
  M.prompts = function() return opts.prompts end

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("support_inbox.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    if opts.key then rex.bind(opts.key, "claude_support_inbox") end
    if opts.watch_key then rex.bind(opts.watch_key, "claude_support_inbox_watch") end
    return M
  end

  return M
end

-- Running as a script -------------------------------------------------------

local inbox = rex.args.inbox
if not inbox then error("give the Front inbox: inbox=inb_xxxx", 0) end
local every = tonumber(rex.args.every) or 900
local model = rex.args.model or "haiku"
local front_host = rex.args.front_host or "app.frontapp.com"
local front_mcp = rex.args.front_mcp or "claude_ai_Front_MCP"
local highlight = rex.args.highlight

-- Rex runs scripts with only the system folders on PATH, so claude isn't
-- found there. Commands get a fuller one, with the `path` argument's first.
local PATH
do
  local dirs = {}
  for d in tostring(rex.args.path or ""):gmatch("[^:]+") do dirs[#dirs + 1] = (d:gsub("^~/", HOME .. "/")) end
  for _, d in ipairs{ "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
      HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" } do
    dirs[#dirs + 1] = d
  end
  PATH = table.concat(dirs, ":")
end

local picker = rex.args.picker_key
local export_command = rex.args.export_command

-- Terminal UI ----------------------------------------------------------------

-- The terminal's own 16 colors, so the board follows its theme.
local C = { reset = "\27[0m", bold = "\27[1m", dim = "\27[2m", reverse = "\27[7m",
  red = "\27[31m", green = "\27[32m", yellow = "\27[33m", blue = "\27[34m",
  magenta = "\27[35m", cyan = "\27[36m" }
local function paint(style, s) return style .. s .. C.reset end

local CHAR = "[%z\1-\127\194-\244][\128-\191]*"   -- one UTF-8 character
local function len(s) local n = 0; for _ in s:gmatch(CHAR) do n = n + 1 end; return n end
-- Length as shown: without color codes and hyperlink targets.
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

-- A terminal hyperlink (OSC 8): clickable where the terminal supports it.
local function link(url, text) return "\27]8;;" .. url .. "\7" .. (text or url) .. "\27]8;;\7" end
local function short_url(url) return (url:gsub("^https?://", "")) end

-- The terminal's width and height, from Rex. The width is one short of the
-- edge so lines never wrap.
local function size()
  local r = rex.block_id and rex.block.call("com.superlogical.terminal", "size", { block_id = rex.block_id })
  return math.max(((r and r.columns) or 100) - 1, 40), (r and r.rows) or 40
end

-- Draw lines over the last frame, at most h of them, with no newline after
-- the last. Writing past the bottom row would scroll the board's top into
-- scrollback on every redraw, so this never does; it also empties
-- scrollback, which holds nothing worth keeping here.
local function draw(lines, h)
  local shown = {}
  for i = 1, math.min(#lines, h) do shown[i] = lines[i] .. "\27[K" end
  io.write("\27[H" .. table.concat(shown, "\r\n") .. "\27[J\27[3J")
  io.flush()
end

-- Add blocks (lists of lines) to out while they fit in h rows, in order.
-- Blocks marked `item` are counted: when some don't fit, the last row says
-- how many, through more(n).
local function stack(out, h, blocks, more)
  local total, shown = 0, 0
  for _, b in ipairs(blocks) do if b.item then total = total + 1 end end
  for _, b in ipairs(blocks) do
    local after = total - shown - (b.item and 1 or 0)
    if #out + #b + (after > 0 and 1 or 0) > h then break end
    for _, line in ipairs(b) do out[#out + 1] = line end
    if b.item then shown = shown + 1 end
  end
  if shown < total then out[#out + 1] = more(total - shown) end
end

-- left and right ends of one line w wide.
local function spread(left, right, w)
  return left .. string.rep(" ", math.max(w - vlen(left) - vlen(right), 1)) .. right
end

local UTC_OFFSET = os.time() - os.time(os.date("!*t"))
-- "2026-11-23T17:35:36.164Z" -> seconds since the epoch.
local function epoch(iso)
  local y, mo, d, h, mi, s = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  return os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(s) } + UTC_OFFSET
end
local function ago(t)
  if not t then return "" end
  local d = os.time() - t
  if d < 60 then return "now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end
local function countdown(t)
  local d = math.max(t - os.time(), 0)
  if d >= 60 then return math.floor(d / 60) .. "m" end
  return d .. "s"
end
local function bar(frac, n)
  local k = math.floor(math.max(0, math.min(1, frac)) * n + 0.5)
  return string.rep("▰", k) .. string.rep("▱", n - k)
end
local function keycap(k) return paint(C.reverse .. C.bold, " " .. k .. " ") end

-- A rounded box w wide, with `title` and `right` on its top border.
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

-- A section heading: "── Label ─────".
local function rule(label, w, style)
  return paint(style, "── " .. label .. " ") .. paint(C.dim, string.rep("─", math.max(w - len(label) - 4, 0)))
end

local ICON = { new = { "✦", C.yellow }, updated = { "↻", C.cyan }, done = { "✓", C.green },
               removed = { "−", C.green }, failed = { "✗", C.red }, info = { "·", C.dim } }
local events = {}   -- the last few changes, oldest first
local function event(kind, msg)
  events[#events + 1] = { time = os.date("%H:%M"), kind = kind, msg = msg }
  while #events > 8 do table.remove(events, 1) end
end
-- The newest events that fit in `room` rows, under a heading.
local function recent(out, w, room)
  local n = math.min(#events, room - 2)
  if n < 1 then return end
  out[#out + 1] = ""
  out[#out + 1] = rule("Recent", w, C.dim)
  for i = #events - n + 1, #events do
    local e = events[i]
    local icon = ICON[e.kind] or ICON.info
    out[#out + 1] = " " .. paint(C.dim, e.time) .. "  " .. paint(icon[2], icon[1]) .. " "
      .. fit(e.msg, w - 10)
  end
end

local function front_url(t) return "https://" .. front_host .. "/open/" .. t.conversation end

-- What the board shows besides the tickets.
local view = { checked = nil, cost = nil, busy = nil, failure = nil }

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

local function report(f)
  local parts = { "state=" .. f.state }
  if f.kind then parts[#parts + 1] = "kind=" .. f.kind end
  if f.id then parts[#parts + 1] = "id=" .. f.id end
  if f.app then parts[#parts + 1] = "app=" .. f.app end
  if f.title then parts[#parts + 1] = "title=" .. b64(f.title:gsub("%c", " "):sub(1, 180)) end
  if f.msg then parts[#parts + 1] = "msg=" .. b64(f.msg:gsub("%c", " "):sub(1, 1500)) end
  io.write("\27]7501;" .. table.concat(parts, ":") .. "\7")
  io.flush()
end

local SCHEMA = rex.json.encode({
  type = "object", required = { "me", "tickets" },
  properties = {
    me = { type = "string" },
    tickets = { type = "array", items = {
      type = "object",
      required = { "ticket", "conversation", "subject", "status", "category", "assignee", "updated_at" },
      properties = {
        ticket = { type = "string" }, conversation = { type = "string" },
        subject = { type = "string" }, status = { type = "string" },
        category = { type = "string" }, assignee = { type = { "string", "null" } },
        updated_at = { type = "string" },
      },
    } },
  },
})

-- Ask a headless Claude for every ticket in the inbox whose ticket status is
-- open or waiting, however old. Listing by ticket status finds them all, even
-- those Front rules archived, so each check gives the whole list.
local function check()
  local prompt = table.concat({
    "List Front support tickets for the inbox " .. inbox .. ". Read-only: change nothing.",
    "1. Call get_my_identity; put its alias in \"me\".",
    "2. Call list_statuses. Keep every status whose category is \"open\" or \"waiting\".",
    "3. For each kept status, call search_conversations with scope all_inboxes and filters {inboxId: "
      .. inbox .. ", statusId: <the status id>}, following nextCursor until it's absent. "
      .. "These calls don't depend on each other; make them together.",
    "Add an entry to \"tickets\" for every conversation from step 3: ticket = its first ticketIds "
      .. "value (or its id if none), conversation = id, subject, status = ticketStatus.name, "
      .. "category = ticketStatus.category, assignee = assigneeAlias (null if none), "
      .. "updated_at = updatedAt. Copy values exactly.",
  }, "\n")
  local tools = {}
  for _, name in ipairs{ "get_my_identity", "list_statuses", "search_conversations" } do
    tools[#tools + 1] = "mcp__" .. front_mcp .. "__" .. name
  end
  tools = table.concat(tools, ",")
  local r, err = rex.exec({ "claude", "-p", "--model", model, "--output-format", "json",
    "--no-session-persistence", "--settings", '{"disableAllHooks":true}',
    "--allowedTools", tools,
    "--json-schema", SCHEMA, "--", prompt },
    -- No REX_* variables: the headless Claude isn't a Rex session to name.
    { timeout = 600, env = { PATH = PATH, REX_SESSION = false, REX_BLOCK = false } })
  if r == nil then return nil, err end
  local out = rex.json.decode(r.stdout)
  if not (r.ok and out and not out.is_error and out.structured_output) then
    return nil, (out and out.result) or r.stderr
  end
  return out.structured_output, out.total_cost_usd
end

local state = nil
do
  local f = io.open(STATE_FILE, "r")
  if f then state = rex.json.decode(f:read("*a")); f:close() end
end
if state and state.inbox ~= inbox then state = nil end

local function save()
  rex.exec{ "mkdir", "-p", STATE_DIR }
  local f = assert(io.open(STATE_FILE .. ".tmp", "w"))
  f:write(rex.json.encode(state, { indent = true }))
  f:close()
  os.rename(STATE_FILE .. ".tmp", STATE_FILE)
end

local shown = {}  -- record id -> true

-- A ticket status as a colored badge: open yellow, waiting blue, and magenta
-- for statuses that match `highlight`.
local function pill(t)
  local special = highlight and t.status:lower():find(highlight)
  local style = special and C.magenta or (t.category == "open" and C.yellow or C.blue)
  return paint(C.reverse .. style, " " .. t.status .. " ")
end

local function render()
  local w, h = size()
  local out = {}
  local tickets = (state and state.tickets) or {}
  local me = state and state.me
  -- Tickets waiting on the customer need nothing until the customer replies,
  -- which opens them again, so they're only counted; one with a running
  -- export still gets a card.
  local mine, rest, waiting = {}, {}, 0
  for _, t in ipairs(tickets) do
    if needs_me(t, me) then mine[#mine + 1] = t
    elseif t.category == "waiting" and not (view.exports and view.exports[t.ticket]) then waiting = waiting + 1
    else rest[#rest + 1] = t end
  end
  local newest = function(a, b) return a.updated_at > b.updated_at end
  table.sort(mine, newest)
  table.sort(rest, newest)

  local count = (#mine > 0 and paint(C.bold .. C.yellow, "● " .. #mine) .. paint(C.dim, " need you")
      or paint(C.bold .. C.green, "✓ none need you"))
    .. (#rest > 0 and paint(C.dim, "   ○ " .. #rest .. " more open") or "")
    .. (waiting > 0 and paint(C.dim, "   ⏸ " .. waiting .. (w >= 110 and " waiting on customer" or " waiting")) or "")
  local timing = view.busy and paint(C.cyan, "⟳ " .. view.busy)
    or (view.checked and (paint(C.dim, "next check in " .. countdown(view.checked + every) .. "  ")
      .. paint(C.cyan, bar((os.time() - view.checked) / every, 8))) or "")
  local body = {
    spread(count, timing, w - 4),
    spread(keycap(picker or "Claude: Pick Support Tickets…") .. paint(C.dim, "  pick tickets to work on"),
      view.cost and paint(C.dim, string.format("last check $%.3f", view.cost)) or "", w - 4),
  }
  if view.failure then body[#body + 1] = paint(C.red, "✗ check failed: " .. fit(view.failure, w - 22)) end
  box(out, w, "SUPPORT INBOX", view.checked and ("checked " .. os.date("%H:%M", view.checked)) or nil, body)

  local blocks = {}
  local function ticket(t, mark, style)
    blocks[#blocks + 1] = { item = true, "",
      spread(" " .. paint(style, mark) .. " " .. paint(C.bold, t.ticket) .. "  " .. pill(t),
        paint(C.dim, (t.assignee or "unassigned") .. " · " .. ago(epoch(t.updated_at))) .. " ", w),
      "   " .. fit(t.subject, w - 4),
      spread("   " .. paint(C.blue, "↗ " .. link(front_url(t), short_url(front_url(t)))),
        t.session and (paint(C.green, "▶ session open") .. " ") or "", w),
    }
    local ex = view.exports and view.exports[t.ticket]
    if ex then
      local head = "⇣ " .. (ex.count > 1 and (ex.count .. " exports") or "export") .. " running " .. ex.elapsed
      local card = blocks[#blocks]
      card[#card + 1] = "   " .. paint(C.cyan, head)
        .. (ex.progress and paint(C.dim, " · " .. fit(ex.progress, math.max(w - 7 - len(head), 4))) or "")
    end
  end
  if #mine > 0 then
    blocks[#blocks + 1] = { "", rule("Needs you", w, C.bold .. C.yellow) }
    for _, t in ipairs(mine) do ticket(t, "●", C.yellow) end
  end
  if #rest > 0 then
    blocks[#blocks + 1] = { "", rule("Open", w, C.dim) }
    for _, t in ipairs(rest) do ticket(t, "○", C.dim) end
  end
  stack(out, h, blocks, function(k)
    return paint(C.dim, fit(" + " .. k .. " more, listed by "
      .. (picker or "Claude: Pick Support Tickets…"), w))
  end)
  recent(out, w, h - #out)
  draw(out, h)
end

-- Running exports ---------------------------------------------------------------

-- "1-02:03:04", "02:03:04" or "03:04" (ps etime) -> "1d2h", "2h03m", "3m".
local function elapsed(e)
  local d, h, m, s = e:match("^(%d+)%-(%d+):(%d+):(%d+)$")
  if not d then h, m, s = e:match("^(%d+):(%d+):(%d+)$") end
  if not h then m, s = e:match("^(%d+):(%d+)$") end
  d, h, m = tonumber(d) or 0, tonumber(h) or 0, tonumber(m) or 0
  if d > 0 then return d .. "d" .. h .. "h" end
  if h > 0 then return string.format("%dh%02dm", h, m) end
  return math.max(m, 1) .. "m"
end

-- The last non-empty line of a file, without a leading "12:34:56Z " time.
local function last_line(path)
  local f = io.open(path, "rb")
  if f == nil then return nil end
  local size = f:seek("end")
  f:seek("set", math.max(size - 4096, 0))
  local tail = f:read("*a") or ""
  f:close()
  local line
  for l in tail:gmatch("[^\r\n]+") do if l:match("%S") then line = l end end
  return line and (line:gsub("^%d%d:%d%d:%d%dZ?%s+", ""))
end

-- ticket ID -> { count, oldest elapsed time, progress line }, for each ticket
-- with an export_command process whose command line has the ticket's ID.
local function running_exports()
  if not export_command or state == nil then return {} end
  local r = rex.exec({ "ps", "-axo", "pid=,etime=,command=" }, { env = { PATH = PATH }, timeout = 5 })
  if r == nil or not r.ok then return {} end
  local found = {}
  -- The program itself, or the script an interpreter (bash, python3) runs:
  -- the first or second word ends with export_command. A shell command that
  -- only mentions it, such as a grep of its log, doesn't count.
  local function is_export(command)
    local first, second = command:match("^(%S+)%s*(%S*)")
    for _, word in ipairs{ first or "", second or "" } do
      if word:sub(-#export_command) == export_command then return true end
    end
    return false
  end
  for line in r.stdout:gmatch("[^\n]+") do
    local pid, etime, command = line:match("^%s*(%d+)%s+(%S+)%s+(.*)$")
    if command and is_export(command) then
      for _, t in ipairs(state.tickets or {}) do
        local at = command and command:find(t.ticket, 1, true)
        if at and not command:sub(at + #t.ticket, at + #t.ticket):match("%d") then
          local e = found[t.ticket] or { count = 0 }
          e.count = e.count + 1
          if e.elapsed == nil then e.elapsed = elapsed(etime) end
          -- Where it writes its output, e.g. a nohup log.
          local o = rex.exec({ "lsof", "-a", "-p", pid, "-d", "1", "-Fn" }, { env = { PATH = PATH }, timeout = 5 })
          local out = o and o.ok and o.stdout:match("\nn(/[^\n]+)")
          if out and not out:match("^/dev/") then e.progress = last_line(out) or e.progress end
          found[t.ticket] = e
        end
      end
    end
  end
  return found
end

-- Whether a launch session is open for a ticket, found by its tab label.
local function session_open(tab)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local v = rex.session.view{ session_id = s.session_id }
    for _, win in ipairs((v and v.windows) or {}) do
      if win.label == tab then return true end
    end
  end
  return false
end

local function poll()
  view.busy = "checking Front…"
  report{ state = "working", app = "support", msg = view.busy }
  render()
  local result, cost = check()
  view.busy = nil
  if result == nil then
    view.failure = tostring(cost)
    event("failed", "Front check failed")
    report{ state = "error", app = "support", msg = "Front check failed; see the terminal" }
    render()
    return
  end
  view.failure = nil

  -- The check lists every open or waiting ticket, so it replaces the list:
  -- a ticket that was resolved, or moved to another inbox, drops out. Tickets
  -- are matched by conversation, since a conversation's ticket ID can change.
  local before = {}
  if state then for _, t in ipairs(state.tickets) do before[t.conversation] = t end end
  local list, seen = {}, {}
  for _, t in ipairs(result.tickets) do
    if (t.category == "open" or t.category == "waiting") and not seen[t.conversation] then
      seen[t.conversation] = true
      local b = before[t.conversation]
      if b == nil then
        if state then event("new", t.ticket .. "  " .. t.subject) end
      elseif b.status ~= t.status then
        event("updated", t.ticket .. "  " .. b.status .. " → " .. t.status)
      elseif b.assignee ~= t.assignee then
        event("updated", t.ticket .. "  assigned to " .. (t.assignee or "nobody"))
      end
      t.session = rex.args.workspace and session_open(rex.args.workspace .. " " .. t.ticket) or nil
      list[#list + 1] = t
    end
  end
  for conversation, b in pairs(before) do
    if not seen[conversation] then event("done", b.ticket .. "  no longer open or waiting here") end
  end
  state = { inbox = inbox, me = result.me, tickets = list,
            checked_at = os.date("!%Y-%m-%dT%H:%M:%SZ"), checked_at_local = os.date("%H:%M") }
  save()

  -- Status items: one per ticket; clear those that are gone.
  local now, mine = {}, 0
  for _, t in ipairs(list) do
    local id = "ticket/" .. t.ticket:gsub("[^%w_.+-]", "-")
    now[id] = true
    local needs = needs_me(t, result.me)
    if needs then mine = mine + 1 end
    report{ state = needs and "blocked" or "idle", kind = needs and "question" or nil,
            id = id, app = "support", title = t.ticket,
            msg = t.status .. " · " .. (t.assignee or "unassigned") .. " · " .. t.subject }
  end
  for id in pairs(shown) do
    if not now[id] then report{ state = "clear", id = id } end
  end
  shown = now
  view.checked, view.cost = os.time(), tonumber(cost)
  report{ state = "idle", app = "support",
          msg = mine .. (mine == 1 and " ticket needs you" or " tickets need you")
            .. ", " .. #list .. " open or waiting" }
  render()
end

poll()
rex.every(every, poll)
if export_command then
  local function exports()
    view.exports = running_exports()
    render()
  end
  exports()
  rex.every(30, exports)
end
rex.every(15, render)   -- keeps the countdown and ages current
-- rex do prints a "listening" line once the script is set up; draw over it.
rex.after(0.5, render)
