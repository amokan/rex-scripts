-- A dashboard for Rex: every session as a card in a grid, with each terminal
-- that reports a status (Claude Code, the inbox watchers, any program using the
-- program status protocol) and what it's doing. Click a card, or press its
-- number, to switch Rex to that session.
--
-- Load it from init.lua:
--
--   require("dashboard").setup{
--     key = "ctrl+space>d",          -- Claude: Dashboard (opens it, starting it if needed)
--     number_keys = "ctrl+space",    -- ctrl+space, then 1..9: go to card 1..9 from anywhere
--     -- What kind of work a launch.lua session is, from the item it was opened
--     -- for (its route's or investigation's label): { Lua pattern, kind }, the
--     -- first match wins. The kinds ticket, investigation, slack and linear have
--     -- their own symbol; any other name is shown as written.
--     kinds = {
--       { "^TKT%-%d+$", "ticket" },
--       { "^inv ", "investigation" },
--     },
--   }
--
-- PR reviews and the inbox watchers are recognized without `kinds`.
--
-- Going to a session focuses its most urgent terminal: one that's blocked,
-- then failed, finished, working. From a key binding this always works. A
-- click in the dashboard asks the Rex app to switch, which the app only allows
-- with Remote Control on (Settings > General > Client Info); without it, the
-- dashboard says which key to press instead.
--
-- In the dashboard: click a card or press 1-9 to go there, q to quit.

local TERM = "com.superlogical.terminal"
local TAB = "rex-dashboard"
local RANK = { blocked = 1, error = 2, done = 3, working = 4, idle = 5 }

-- The `kinds` rules from setup. The view, which runs as its own script, asks
-- the claude_dashboard_kinds action for them.
local kinds = {}

-- Sessions and their statuses (both modes) -------------------------------------

-- The folder a terminal last reported, as a plain path.
local function block_dir(session_id, block_id)
  local r = rex.block.call(TERM, "pwd", { session_id = session_id, block_id = block_id })
  local url = r and r.pwd
  if url == nil or url == "" then return nil end
  local path = url:match("^file://[^/]*(/.*)$") or url
  return (path:gsub("%%(%x%x)", function(h) return string.char(tonumber(h, 16)) end))
end

-- What kind of session this is, from the tab labels the rex-workflows actions
-- give their sessions. Tab labels stay put when a Claude renames its session.
local function kind_of(windows)
  for _, w in ipairs(windows) do
    local label = w.label or ""
    if label == "pr-review-inbox" or label == "support-inbox" or label == "inbox" then return "watcher" end
    if label:match("^review .+#%d+$") then return "review" end
  end
  for _, w in ipairs(windows) do
    local item = (w.label or ""):match("^%S+ (.+)$")   -- launch.lua: "<workspace> <item>"
    if item then
      for _, rule in ipairs(kinds) do
        if item:match(rule[1]) then return rule[2] end
      end
    end
  end
  return nil
end

-- Every session except the dashboard's own, in Rex's order, each with the
-- terminals that report a status:
--   { session_id, label, state, terminals = { { block_id, name, state, app, msg, waiting } } }
-- state is the most urgent of its terminals' (blocked, error, done, working, idle) or nil.
local function snapshot()
  local list = rex.call("session.attach_all", { event_scope = "session" })
  local out = {}
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    local windows = (view and view.windows) or {}
    local mine = false
    for _, w in ipairs(windows) do if w.label == TAB then mine = true end end
    if not mine then
      local card = { session_id = s.session_id, label = s.label, terminals = {}, kind = kind_of(windows) }
      for _, w in ipairs(windows) do
        for _, layer in ipairs(w.layers or {}) do
          for _, b in ipairs(layer.blocks or {}) do
            local st = rex.block.call(TERM, "program_status",
              { session_id = s.session_id, block_id = b.block_id })
            local records = (st and st.records) or {}
            if #records > 0 then
              local root, best, waiting = nil, nil, 0
              for _, r in ipairs(records) do
                if r.id == nil or r.id == "" then root = r end
                if r.state == "blocked" then waiting = waiting + 1 end
                if best == nil or (RANK[r.state] or 9) < (RANK[best.state] or 9) then best = r end
              end
              root = root or best
              -- A name: the tab's label unless it's a default one, else the
              -- terminal's label unless it's "shell", else its folder.
              local name = w.label
              if name == nil or name:match("^Window %x+$") then
                name = (b.label ~= "shell" and b.label) or nil
              end
              if name == nil then
                local dir = block_dir(s.session_id, b.block_id)
                name = dir and dir:match("([^/]+)/?$") or "terminal"
              end
              card.terminals[#card.terminals + 1] = {
                block_id = b.block_id, name = name, state = best.state,
                app = best.effective_app or best.app, msg = root.msg or best.msg, waiting = waiting,
                updated_at = root.updated_at or best.updated_at,
              }
            end
          end
        end
      end
      table.sort(card.terminals, function(a, b) return (RANK[a.state] or 9) < (RANK[b.state] or 9) end)
      card.state = card.terminals[1] and card.terminals[1].state or nil
      out[#out + 1] = card
    end
  end
  return out
end

-- Focus a card's most urgent terminal (server state; always allowed).
local function focus_card(card)
  local t = card.terminals[1]
  if t then rex.session.focus_block{ session_id = card.session_id, block_id = t.block_id } end
end

-- Loaded from init.lua --------------------------------------------------------

if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local opts = { key = nil, number_keys = nil, label = "dashboard", kinds = {} }
  local KNOWN = { key = true, number_keys = true, label = true, kinds = true }

  local function show(ctx, session_id)
    if ctx.origin == "key" or ctx.origin == "palette" then
      pcall(rex.client.queue, "session.select", { session_id = session_id })
    end
  end

  local function dashboard_session()
    local list = rex.call("session.attach_all", { event_scope = "session" })
    for _, s in ipairs((list and list.sessions) or {}) do
      local view = rex.session.view{ session_id = s.session_id }
      for _, w in ipairs((view and view.windows) or {}) do
        if w.label == TAB then return s.session_id end
      end
    end
  end

  rex.action{
    name = "claude_dashboard",
    title = "Claude: Dashboard",
    description = "Show every Rex session and what it's doing, starting the dashboard if needed.",
    category = "Claude",
    run = function(ctx)
      local sid = dashboard_session()
      if sid == nil then
        local line = "rex do '" .. SCRIPT:gsub("'", "'\\''") .. "' --all"
        if opts.number_keys then
          line = line .. " 'number_keys=" .. opts.number_keys:gsub("'", "'\\''") .. "'"
        end
        local s, err = rex.call("session.create", {
          label = opts.label,
          initial_windows = { {
            window_label = TAB,
            layout = { block = { flavor = "com.superlogical.terminal.shell", label = TAB,
              options = { cwd = os.getenv("HOME"), initial_input = line .. "\r" } } },
          } },
        })
        if s == nil then error(err, 0) end
        sid = s.session_id
      end
      show(ctx, sid)
      return { session_id = sid }
    end,
  }

  rex.action{
    name = "claude_dashboard_go",
    title = "Claude: Go to Dashboard Card",
    description = "Go to the session on dashboard card N, focused on its most urgent terminal.",
    category = "Claude",
    args = { n = "integer" },
    run = function(ctx, args)
      local card = snapshot()[args.n]
      if card == nil then return { none = true } end
      focus_card(card)
      show(ctx, card.session_id)
      return { session_id = card.session_id, label = card.label }
    end,
  }

  rex.action{
    name = "claude_dashboard_kinds",
    title = "Claude: List Dashboard Kinds",
    description = "The dashboard's `kinds` rules from setup, for the dashboard view.",
    category = "Claude",
    run = function() return { kinds = opts.kinds } end,
  }

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("dashboard.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    kinds = opts.kinds
    if opts.key then rex.bind(opts.key, "claude_dashboard") end
    if opts.number_keys then
      for i = 1, 9 do rex.bind(opts.number_keys .. ">" .. i, "claude_dashboard_go", { n = i }) end
    end
    return M
  end

  return M
end

-- Running as the dashboard ------------------------------------------------------

do
  local r = rex.invoke("claude_dashboard_kinds")
  kinds = (r and r.kinds) or {}
end

local C = { reset = "\27[0m", bold = "\27[1m", dim = "\27[2m", reverse = "\27[7m",
  red = "\27[31m", green = "\27[32m", yellow = "\27[33m", blue = "\27[34m",
  magenta = "\27[35m", cyan = "\27[36m" }
local function paint(style, s) return style .. s .. C.reset end

local CHAR = "[%z\1-\127\194-\244][\128-\191]*"
local function len(s) local n = 0; for _ in s:gmatch(CHAR) do n = n + 1 end; return n end
local function vlen(s) return len((s:gsub("\27%[[%d;]*m", ""))) end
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
local function pad(s, n) return s .. string.rep(" ", math.max(n - vlen(s), 0)) end

local function size()
  local r = rex.block_id and rex.block.call(TERM, "size", { block_id = rex.block_id })
  return math.max(((r and r.columns) or 100) - 1, 40), (r and r.rows) or 40
end

local LOOK = {
  blocked = { "●", C.yellow, "needs you" }, error = { "✗", C.red, "failed" },
  done = { "✓", C.green, "done" }, working = { "⟳", C.cyan, "working" },
  idle = { "○", C.dim, "idle" },
}
local function look(state) return LOOK[state] or { "·", C.dim, "" } end

-- A spinner for working terminals, advanced by the animation timer.
local SPIN = { "⠋", "⠙", "⠹", "⠸", "⠼", "⠴", "⠦", "⠧", "⠇", "⠏" }
local frame = 1

local UTC_OFFSET = os.time() - os.time(os.date("!*t"))
-- "2026-11-23T10:14:29.436501-07:00" (or ...Z) -> seconds since the epoch.
local function epoch(iso)
  local y, mo, d, h, mi, s, zone = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)[%.%d]*(.*)")
  if not y then return nil end
  local t = os.time{ year = tonumber(y), month = tonumber(mo), day = tonumber(d),
    hour = tonumber(h), min = tonumber(mi), sec = tonumber(s) } + UTC_OFFSET
  local sign, zh, zm = zone:match("([+-])(%d%d):?(%d%d)")
  if sign then t = t - (sign == "+" and 1 or -1) * (tonumber(zh) * 3600 + tonumber(zm) * 60) end
  return t
end
local function ago(t)
  if not t then return "" end
  local d = os.time() - t
  if d < 60 then return "just now" end
  if d < 3600 then return math.floor(d / 60) .. "m ago" end
  if d < 86400 then return math.floor(d / 3600) .. "h ago" end
  return math.floor(d / 86400) .. "d ago"
end

-- One-column symbols (not emoji, which take two columns in some fonts).
local KIND = {
  watcher = { "◎", C.magenta, "watcher" }, review = { "⎇", C.blue, "PR review" },
  ticket = { "✉", C.yellow, "support ticket" }, investigation = { "⌕", C.cyan, "investigation" },
  slack = { "#", C.magenta, "slack thread" }, linear = { "◇", C.blue, "linear ticket" },
}
local OTHER = { "▸", C.dim, "session" }
local function kind_look(kind)
  if kind == nil then return OTHER end
  return KIND[kind] or { "▸", C.dim, kind }
end

local function pill(text, color)
  return paint(C.reverse .. C.bold .. color, " " .. text .. " ")
end

local cards, regions, notice = {}, {}, nil

local SHOWN = 3        -- terminals listed per card before "+N more"
local MIN_BODY = 7     -- inner lines, so short cards in a row still look even

-- One card's inner lines (without the side borders), w - 4 wide.
local function card_body(n, card, w)
  local inner = w - 6          -- two spaces of padding on each side
  local lk = look(card.state)
  local body = { "" }
  local num = n <= 9 and pill(tostring(n), C.dim) .. " " or ""
  local badge = card.state and pill(lk[1] .. " " .. lk[3]:upper(), lk[2]) or ""
  local kl = kind_look(card.kind)
  local glyph = paint(kl[2] .. C.bold, kl[1]) .. " "
  local name = fit(card.label, inner - vlen(num) - vlen(glyph) - vlen(badge) - 2)
  local left = num .. glyph .. paint(C.bold, name)
  body[#body + 1] = left .. string.rep(" ", math.max(inner - vlen(left) - vlen(badge), 1)) .. badge
  local kind = kl[3]:upper()
  body[#body + 1] = paint(C.dim, "┈┈ ") .. paint(kl[2], kind)
    .. paint(C.dim, " " .. string.rep("┈", math.max(inner - len(kind) - 4, 0)))
  if #card.terminals == 0 then
    body[#body + 1] = paint(C.dim, "nothing reporting a status")
  end
  for i, t in ipairs(card.terminals) do
    if i > SHOWN then
      body[#body + 1] = paint(C.dim, "+ " .. (#card.terminals - SHOWN) .. " more")
      break
    end
    local tl = look(t.state)
    local icon = t.state == "working" and SPIN[frame] or tl[1]
    local count = t.waiting > 1 and paint(C.yellow, " (" .. t.waiting .. ")") or ""
    local when = paint(C.dim, ago(epoch(t.updated_at)))
    local head = paint(tl[2], icon) .. " " .. paint(C.bold, fit(t.name, inner - 16)) .. count
    body[#body + 1] = head .. string.rep(" ", math.max(inner - vlen(head) - vlen(when), 1)) .. when
    body[#body + 1] = "  " .. paint(C.dim, fit(t.msg or tl[3], inner - 2))
  end
  return body
end

-- The color of a card's border: its state's, dimmed when idle or quiet.
local function border_color(card)
  return ({ blocked = C.yellow, error = C.red, done = C.green, working = C.cyan })[card.state] or C.dim
end

local function render()
  local w, h = size()
  local out = {}
  regions = {}

  local counts = { blocked = 0, error = 0, done = 0, working = 0 }
  for _, c in ipairs(cards) do
    for _, t in ipairs(c.terminals) do
      if counts[t.state] then counts[t.state] = counts[t.state] + 1 end
    end
  end
  local summary = {}
  for _, st in ipairs{ "blocked", "error", "working", "done" } do
    if counts[st] > 0 then
      local lk = look(st)
      summary[#summary + 1] = paint(lk[2], (st == "working" and SPIN[frame] or lk[1]) .. " " .. counts[st] .. " " .. lk[3])
    end
  end
  local left = pill("REX SESSIONS", C.cyan) .. "   " .. table.concat(summary, paint(C.dim, "  ·  "))
  local right = paint(C.dim, "click a card or press 1–9 · q quits")
  if vlen(left) + vlen(right) + 1 > w then right = "" end
  out[#out + 1] = ""
  out[#out + 1] = " " .. left .. string.rep(" ", math.max(w - 1 - vlen(left) - vlen(right), 1)) .. right
  out[#out + 1] = notice and (" " .. paint(C.yellow, fit(notice, w - 2))) or ""

  -- Grid: as many columns of at least 44 characters as fit; fewer cards widen
  -- to fill the row, up to 72 each.
  local cols = math.max(1, math.min(math.floor((w + 1) / 46), math.max(#cards, 1)))
  local cw = math.min(math.floor((w + 1 - 2) / cols) - 2, 72)
  for i = 1, #cards, cols do
    local row, height = {}, MIN_BODY
    for j = i, math.min(i + cols - 1, #cards) do
      local body = card_body(j, cards[j], cw)
      row[#row + 1] = { body = body, n = j }
      height = math.max(height, #body + 1)
    end
    local top = #out + 1   -- the screen row of this row's top border
    local lines = {}
    for k, cell in ipairs(row) do
      local b = border_color(cards[cell.n])
      local col = {}
      col[#col + 1] = paint(b, "╭" .. string.rep("─", cw - 2) .. "╮")
      for line = 1, height do
        col[#col + 1] = paint(b, "│") .. "  " .. pad(cell.body[line] or "", cw - 6) .. "  " .. paint(b, "│")
      end
      col[#col + 1] = paint(b, "╰" .. string.rep("─", cw - 2) .. "╯")
      local x1 = 2 + (k - 1) * (cw + 2)
      regions[#regions + 1] = { x1 = x1, x2 = x1 + cw - 1, y1 = top, y2 = top + height + 1, n = cell.n }
      for idx, text in ipairs(col) do
        lines[idx] = (lines[idx] or " ") .. text .. "  "
      end
    end
    for _, text in ipairs(lines) do out[#out + 1] = text end
    out[#out + 1] = ""
    if #out > h - 2 then break end
  end
  if #cards == 0 then out[#out + 1] = paint(C.dim, "  No other sessions.") end

  local seen, legend = {}, {}
  for _, c in ipairs(cards) do
    local key = c.kind or "other"
    if not seen[key] then
      seen[key] = true
      local kl = kind_look(c.kind)
      legend[#legend + 1] = paint(kl[2], kl[1]) .. paint(C.dim, " " .. kl[3])
    end
  end
  if #legend > 0 then out[#out + 1] = "  " .. table.concat(legend, "    ") end

  -- Draw over the last frame line by line instead of clearing the screen, so
  -- the animation doesn't flicker. The input helper puts the terminal in raw
  -- mode, where a newline doesn't return to the first column, hence \r\n.
  for i, text in ipairs(out) do out[i] = text .. "\27[K" end
  io.write("\27[H" .. table.concat(out, "\r\n") .. "\27[J")
  io.flush()
end

local pending
local function refresh()
  if pending then pending:cancel() end
  pending = rex.after(0.3, function()
    pending = nil
    cards = snapshot()
    render()
  end)
end

-- The Rex app to ask: the one showing the dashboard's session if there are
-- several (other devices), else the only one. Input handlers have no client in
-- scope, so rex.client.queue can't be used there; client.perform names one.
local function app_client()
  local list = rex.call("client.list", {})
  local apps = {}
  for _, c in ipairs((list and list.clients) or {}) do
    if c.info and c.info.kind == "app" then apps[c.client_id] = true; apps[#apps + 1] = c.client_id end
  end
  if #apps <= 1 then return apps[1] end
  local here = rex.session.list_clients{ session_id = rex.session_id }
  for _, c in ipairs((here and here.clients) or {}) do
    if apps[c.client_id] then return c.client_id end
  end
  return apps[1]
end

local function show_in_app(session_id)
  local client = app_client()
  if client == nil then return false, "no Rex app is connected" end
  local r, err = rex.call("client.perform", { client_id = client, action = "session.select",
    args = { session_id = session_id }, origin = "api" })
  if r == nil then return false, err end
  return true
end

-- Going to a card: focus its terminal, then ask the app to show the session.
local function go(n)
  local card = cards[n]
  if card == nil then return end
  focus_card(card)
  local ok, err = show_in_app(card.session_id)
  if ok then
    notice = nil
  else
    local keys = rex.args.number_keys
    notice = "Couldn't switch: " .. tostring(err)
      .. ((keys and n <= 9) and (" Press " .. keys .. " then " .. n .. " instead.") or "")
  end
  render()
end

-- Input: a helper reads this terminal in raw mode and hands bytes back, so
-- timers and events keep running. Mouse clicks arrive as SGR reports.
local reader
local function restore()
  io.write("\27[?1000l\27[?1006l\27[?25h\27[?1049l")
  io.flush()
  if reader then reader:kill() end
  rex.exec{ "sh", "-c", "stty sane < /dev/tty" }
end

local buffer = ""
local function on_input(data)
  buffer = buffer .. data
  while #buffer > 0 do
    local b, x, y, kind, rest = buffer:match("^\27%[<(%d+);(%d+);(%d+)([Mm])(.*)$")
    if b then
      buffer = rest
      if kind == "M" and tonumber(b) == 0 then
        x, y = tonumber(x), tonumber(y)
        for _, r in ipairs(regions) do
          if x >= r.x1 and x <= r.x2 and y >= r.y1 and y <= r.y2 then go(r.n) end
        end
      end
    elseif buffer:sub(1, 1) == "\27" and #buffer < 16 and not buffer:find("[Mm]") then
      return   -- the rest of an escape sequence is still coming
    else
      local ch = buffer:sub(1, 1)
      buffer = buffer:sub(2)
      if ch == "q" or ch == "\3" then
        restore()
        rex.stop(0)
      elseif ch:match("%d") and ch ~= "0" then
        go(tonumber(ch))
      elseif ch:sub(1, 1) == "\27" then
        buffer = buffer:gsub("^%[[%d;]*%a", "")   -- drop other escape sequences
      end
    end
  end
end

reader = assert(rex.exec.start({ "sh", "-c", "stty raw -echo < /dev/tty; exec dd bs=1 if=/dev/tty 2>/dev/null" },
  { stdout = on_input }))
-- Alternate screen, hidden cursor, mouse clicks reported.
io.write("\27[?1049h\27[?25l\27[?1000h\27[?1006h")
io.flush()

for _, name in ipairs{ "terminal.program_status_changed", "terminal.program_status_removed",
    "session_created", "session_destroyed", "session_label_changed",
    "window_created", "window_closed", "window_label_changed", "block_created", "block_closed" } do
  rex.on(name, function() refresh() end)
end
rex.every(10, function() cards = snapshot(); render() end)
rex.every(0.5, function()
  for _, c in ipairs(cards) do
    if c.state == "working" or (c.terminals[1] and c.terminals[1].state == "working") then
      frame = frame % #SPIN + 1
      render()
      return
    end
    for _, t in ipairs(c.terminals) do
      if t.state == "working" then frame = frame % #SPIN + 1; render(); return end
    end
  end
end)
cards = snapshot()
render()
-- rex do prints a "listening" line once the script is set up; draw over it.
rex.after(0.5, render)
