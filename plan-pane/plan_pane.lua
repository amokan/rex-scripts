-- A side pane beside a Claude Code terminal that shows the plan Claude keeps
-- for its work, with items ticked off as they finish, and what Claude is
-- doing now: its latest message and its last tool calls, from its transcript.
--
-- Load it from init.lua:
--
--   require("plan_pane").setup{
--     key = "ctrl+space>p",   -- Claude: Show or Hide Plan Pane, for the focused pane
--     width = 0.38,           -- the pane's share of the width
--   }
--
-- The plan is a markdown file that Claude writes and updates, one per Rex
-- terminal:
--
--   ~/.local/state/rex-workflows/plans/<terminal>.md
--
-- where <terminal> is $REX_BLOCK without its "block:" prefix. A Claude in Rex
-- can find its own with ${REX_BLOCK#block:}. The pane shows the first heading,
-- `- [ ]` and `- [x]` items (indented items nest), and other lines dimmed.
-- Telling Claude to keep the file, for example in your CLAUDE.md, is up to you.
--
-- Run the action again, from the Claude pane or the plan pane, to hide it.
-- show=true only shows it (a Claude opens its own with `rex do claude_plan_pane
-- show=true block=$REX_BLOCK`); show=false only hides it.
-- The pane closes itself when the terminal it follows closes.

local TERM = "com.superlogical.terminal"
local HOME = os.getenv("HOME") or ""
local STATE_DIR = (os.getenv("XDG_STATE_HOME") or (HOME .. "/.local/state")) .. "/rex-workflows"
local PLANS = STATE_DIR .. "/plans"
-- The plan pane's label is this followed by the ID of the terminal it follows.
local LABEL = "plan "

-- Loaded from init.lua: the action ------------------------------------------------

if rex.args == nil then
  local M = {}
  local SCRIPT = debug.getinfo(1, "S").source:gsub("^@", "")
  local opts = { key = nil, width = 0.38 }
  local KNOWN = { key = true, width = true }

  local function shell_quote(s) return "'" .. s:gsub("'", "'\\''") .. "'" end

  -- Every terminal in the session: { block_id, label }.
  local function close(session_id, block_id)
    local r, err = rex.call("block.close", { session_id = session_id, block_id = block_id })
    if r == nil and err then error("can't close the plan pane: " .. tostring(err), 0) end
    return { hidden = true }
  end

  local function blocks_of(session_id)
    local out = {}
    local view = rex.session.view{ session_id = session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      for _, layer in ipairs(w.layers or {}) do
        for _, b in ipairs(layer.blocks or {}) do out[#out + 1] = b end
      end
    end
    return out
  end

  rex.action{
    name = "claude_plan_pane",
    title = "Claude: Show or Hide Plan Pane",
    description = "Show the plan and recent activity of the Claude in this pane, beside it; run again to hide it.",
    category = "Claude",
    args = {
      block = "string?",   -- the terminal to follow (default: the focused one)
      show = "boolean?",   -- true: show it, or leave it shown; false: hide it, or leave it hidden
    },
    run = function(ctx, args)
      local target = args.block or ctx.block_id
      if target == nil then error("no terminal to show a plan for", 0) end
      local blocks = blocks_of(ctx.session_id)

      -- Run from the plan pane itself: hide it.
      for _, b in ipairs(blocks) do
        if b.block_id == target and (b.label or ""):sub(1, #LABEL) == LABEL then
          if args.show == true then return { shown = true, existing = true } end
          return close(ctx.session_id, target)
        end
      end
      -- Already shown for this terminal: hide it.
      for _, b in ipairs(blocks) do
        if b.label == LABEL .. target then
          if args.show == true then return { shown = true, existing = true } end
          return close(ctx.session_id, b.block_id)
        end
      end
      if args.show == false then return { hidden = true } end

      local line = "rex do " .. shell_quote(SCRIPT) .. " " .. shell_quote("target=" .. target)
      local r, err = rex.call("session.new_split", {
        session_id = ctx.session_id,
        anchor_id = target,
        direction = "horizontal",
        side = "after",
        ratio = 1 - opts.width,
        focus = false,
        layout = { block = { flavor = "com.superlogical.terminal.shell", label = LABEL .. target,
          options = { cwd = HOME, initial_input = "clear; exec " .. line .. "\r" } } },
      })
      if r == nil then error(err, 0) end
      return { shown = true, target = target }
    end,
  }

  function M.setup(user)
    for k, v in pairs(user or {}) do
      if not KNOWN[k] then error("plan_pane.setup: unknown option " .. k, 2) end
      opts[k] = v
    end
    if type(opts.width) ~= "number" or opts.width <= 0.1 or opts.width >= 0.9 then
      error("plan_pane.setup: width is a fraction between 0.1 and 0.9", 2)
    end
    if opts.key then rex.bind(opts.key, "claude_plan_pane") end
    return M
  end

  return M
end

-- Running as a script: the pane ------------------------------------------------

local target = rex.args.target
if type(target) ~= "string" or target == "" then error("target=<block id> is required", 0) end
local CLAUDE_DIR = os.getenv("CLAUDE_CONFIG_DIR") or (HOME .. "/.claude")
local PLAN = PLANS .. "/" .. target:gsub("^block:", "") .. ".md"

-- Terminal UI ----------------------------------------------------------------

local C = { reset = "\27[0m", bold = "\27[1m", dim = "\27[2m",
  red = "\27[31m", green = "\27[32m", yellow = "\27[33m", blue = "\27[34m",
  magenta = "\27[35m", cyan = "\27[36m" }
local function paint(style, s) return style .. s .. C.reset end

local CHAR = "[%z\1-\127\194-\244][\128-\191]*"   -- one UTF-8 character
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

-- s split into lines at most w wide, breaking at spaces where it can.
local function wrap(s, w)
  local lines, cur = {}, ""
  for word in s:gmatch("%S+") do
    while len(word) > w do
      if cur ~= "" then lines[#lines + 1] = cur; cur = "" end
      local head = fit(word, w + 1):gsub("…$", "")
      lines[#lines + 1] = head
      word = word:sub(#head + 1)
    end
    if cur == "" then cur = word
    elseif len(cur) + 1 + len(word) <= w then cur = cur .. " " .. word
    else lines[#lines + 1] = cur; cur = word end
  end
  if cur ~= "" then lines[#lines + 1] = cur end
  return lines
end

local function spread(left, right, w)
  return left .. string.rep(" ", math.max(w - vlen(left) - vlen(right), 1)) .. right
end

local function rule(label, w, style)
  return paint(style, "── " .. label .. " ") .. paint(C.dim, string.rep("─", math.max(w - len(label) - 4, 0)))
end

local function bar(frac, n)
  local k = math.floor(math.max(0, math.min(1, frac)) * n + 0.5)
  return string.rep("▰", k) .. string.rep("▱", n - k)
end

local function size()
  local r = rex.block_id and rex.block.call(TERM, "size", { block_id = rex.block_id })
  return math.max(((r and r.columns) or 50) - 1, 20), (r and r.rows) or 40
end

local last_frame
local function draw(lines, h)
  local shown = {}
  for i = 1, math.min(#lines, h) do shown[i] = lines[i] .. "\27[K" end
  local frame = "\27[H" .. table.concat(shown, "\r\n") .. "\27[J\27[3J"
  if frame == last_frame then return end
  last_frame = frame
  io.write("\27[?25l" .. frame)
  io.flush()
end

-- "2026-11-23T17:35:36.164Z" -> seconds since the epoch. Plain arithmetic on
-- the UTC fields, so neither the local zone nor daylight saving time matters.
local function epoch(iso)
  local y, mo, d, h, mi, s = (iso or ""):match("(%d+)-(%d+)-(%d+)T(%d+):(%d+):(%d+)")
  if not y then return nil end
  y, mo, d = tonumber(y), tonumber(mo), tonumber(d)
  if mo <= 2 then y = y - 1 end
  local era = math.floor(y / 400)
  local yoe = y - era * 400
  local doy = math.floor((153 * ((mo + 9) % 12) + 2) / 5) + d - 1
  local days = era * 146097 + yoe * 365 + math.floor(yoe / 4) - math.floor(yoe / 100) + doy - 719468
  return days * 86400 + tonumber(h) * 3600 + tonumber(mi) * 60 + tonumber(s)
end

local function clock(iso)
  local t = epoch(iso)
  if not t then return string.rep(" ", 7) end
  -- As people say it, in local time, right-aligned: " 5:19pm", "11:02am".
  local hh = tonumber(os.date("%H", t))
  local text = ((hh % 12 == 0) and 12 or hh % 12) .. os.date(":%M", t) .. (hh < 12 and "am" or "pm")
  return string.rep(" ", 7 - #text) .. text
end

-- Reading files ---------------------------------------------------------------

local function read_file(path)
  local f = io.open(path, "rb")
  if f == nil then return nil end
  local s = f:read("*a")
  f:close()
  return s
end

local function decode(s)
  local ok, v = pcall(rex.json.decode, s or "")
  if ok then return v end
end

-- The plan: { title, items = { {depth, done, text} }, notes } or nil.
local function read_plan()
  local text = read_file(PLAN)
  if text == nil then return nil end
  local plan = { items = {}, rows = {} }
  for line in (text .. "\n"):gmatch("([^\n]*)\n") do
    local indent, mark, item = line:match("^(%s*)[-*] %[([ xX~])%] (.*)$")
    local heading = line:match("^#+%s+(.*)$")
    if item then
      local row = { kind = "item", depth = math.floor(#indent:gsub("\t", "  ") / 2),
                    done = mark == "x" or mark == "X", text = item }
      plan.items[#plan.items + 1] = row
      plan.rows[#plan.rows + 1] = row
    elseif heading and plan.title == nil then
      plan.title = heading
    elseif heading then
      plan.rows[#plan.rows + 1] = { kind = "heading", text = heading }
    elseif line:match("%S") then
      plan.rows[#plan.rows + 1] = { kind = "note", text = (line:gsub("^%s+", "")) }
    end
  end
  return plan
end

-- The Claude in the target terminal: { pid } from its process, or nil, plus
-- "gone" when the terminal has closed.
local function target_exists()
  local view = rex.session.view{}
  for _, w in ipairs((view and view.windows) or {}) do
    for _, layer in ipairs(w.layers or {}) do
      for _, b in ipairs(layer.blocks or {}) do
        if b.block_id == target then return true end
      end
    end
  end
  return false
end

local function claude_pid()
  local ok, p = pcall(rex.block.call, TERM, "process", { block_id = target })
  if not ok or p == nil then
    if not target_exists() then return nil, "gone" end
    return nil
  end
  local fg = p.foreground
  if fg and (fg.argv0 == "claude" or (fg.path or ""):match("/claude/versions/")) then return fg.pid end
end

-- The program status Claude reports (working, blocked, idle, …).
local function claude_state()
  local ok, st = pcall(rex.block.call, TERM, "program_status", { block_id = target })
  if not ok then return nil end
  for _, r in ipairs((st and st.records) or {}) do
    if (r.id == nil or r.id == "") and r.effective_app == "claude-code" then return r.state end
  end
end

-- Claude's transcript, read as it grows ------------------------------------------

local FIRST_READ = 4 * 1024 * 1024   -- how far back to start in a long transcript
local tr = { session = nil, path = nil, offset = 0, calls = {}, said = nil, asked = nil }

local function transcript_path(session_id)
  local r = rex.exec({ "/bin/sh", "-c", 'ls -t "$1"/projects/*/"$2".jsonl 2>/dev/null | head -1',
    "sh", CLAUDE_DIR, session_id }, { timeout = 5 })
  local path = r and r.ok and r.stdout:gsub("%s+$", "")
  if path and path ~= "" then return path end
end

local function short_path(p)
  if type(p) ~= "string" then return "" end
  local parent, name = p:match("([^/]+)/([^/]+)$")
  return parent and (parent .. "/" .. name) or p
end

-- One line saying what a tool call did.
local function describe(name, input)
  input = type(input) == "table" and input or {}
  local what
  if name == "Bash" then what = input.description or input.command
  elseif name == "Read" or name == "Edit" or name == "Write" or name == "NotebookEdit" then what = short_path(input.file_path)
  elseif name == "Grep" or name == "Glob" then what = input.pattern
  elseif name == "Agent" then what = input.description
  elseif name == "SendMessage" then what = "to " .. tostring(input.to)
  elseif name == "Skill" then what = input.skill
  elseif name == "ToolSearch" then what = input.query
  elseif name == "AskUserQuestion" then
    local q = type(input.questions) == "table" and input.questions[1]
    what = q and (q.header or q.question)
  else
    for _, v in pairs(input) do if type(v) == "string" then what = v; break end end
  end
  local server, tool = name:match("^mcp__(.-)__(.+)$")
  if server then name = (server:gsub("^claude_ai_", ""):gsub("_", " ")) .. ": " .. tool end
  return name, (tostring(what or ""):gsub("%s+", " "))
end

local function take(d)
  if d.isSidechain then return end
  -- A message you sent while Claude was working.
  local a = d.attachment
  if d.type == "attachment" and type(a) == "table" and a.type == "queued_command"
      and type(a.origin) == "table" and a.origin.kind == "human" and type(a.prompt) == "string" then
    tr.asked = { at = d.timestamp, text = a.prompt }
    return
  end
  local msg = d.message
  if type(msg) ~= "table" then return end
  if d.type == "assistant" and type(msg.content) == "table" then
    for _, c in ipairs(msg.content) do
      if c.type == "tool_use" then
        local name, what = describe(c.name or "?", c.input)
        tr.calls[#tr.calls + 1] = { at = d.timestamp, name = name, what = what }
        while #tr.calls > 40 do table.remove(tr.calls, 1) end
      elseif c.type == "text" and type(c.text) == "string" and c.text:match("%S") then
        tr.said = { at = d.timestamp, text = c.text }
      end
    end
  elseif d.type == "user" then
    local text = msg.content
    if type(text) == "table" then
      text = nil
      for _, c in ipairs(msg.content) do
        if c.type == "tool_result" then return end
        if c.type == "text" then text = c.text end
      end
    end
    -- Your own prompts, not the reminders and command output Claude Code adds.
    if type(text) == "string" and text:match("%S") and not text:match("^%s*<") then
      tr.asked = { at = d.timestamp, text = text }
    end
  end
end

local function read_transcript(session_id)
  if session_id ~= tr.session then
    tr.session, tr.path, tr.offset, tr.calls, tr.said, tr.asked = session_id, nil, 0, {}, nil, nil
  end
  if tr.path == nil then
    tr.path = transcript_path(session_id)
    if tr.path == nil then return end
  end
  local f = io.open(tr.path, "rb")
  if f == nil then tr.path = nil; return end
  local size = f:seek("end")
  if size < tr.offset then tr.offset, tr.calls, tr.said, tr.asked = 0, {}, nil, nil end
  if tr.offset == 0 and size > FIRST_READ then tr.offset = size - FIRST_READ end
  if size == tr.offset then f:close(); return end
  f:seek("set", tr.offset)
  local data = f:read(size - tr.offset)
  f:close()
  local cut = data:find("\n[^\n]*$")
  if cut == nil then return end
  tr.offset = tr.offset + cut
  for line in data:sub(1, cut):gmatch("[^\n]+") do
    -- Conversation lines start with parentUuid; request logs and the rest are skipped.
    if line:sub(1, 14) == '{"parentUuid":' then
      local d = decode(line)
      if type(d) == "table" then take(d) end
    end
  end
end

-- Rendering -------------------------------------------------------------------

local STATE_STYLE = { working = C.cyan, blocked = C.yellow, error = C.red, done = C.green, idle = C.dim }

local function render()
  local w, h = size()
  local pid, gone = claude_pid()
  if gone then
    -- The terminal this pane follows has closed: close the pane too.
    local view = rex.session.view{}
    rex.call("block.close", { session_id = view and view.session_id, block_id = rex.block_id })
    return
  end
  local session = pid and decode(read_file(CLAUDE_DIR .. "/sessions/" .. pid .. ".json"))
  if type(session) == "table" and session.sessionId then read_transcript(session.sessionId) end

  local out = {}
  local plan = read_plan()
  if plan then
    local done = 0
    for _, it in ipairs(plan.items) do if it.done then done = done + 1 end end
    local total = #plan.items
    local progress = total > 0 and (paint(C.dim, done .. "/" .. total .. " ") .. paint(C.green, bar(done / total, 8))) or ""
    out[#out + 1] = spread(paint(C.bold, fit(plan.title or "Plan", w - vlen(progress) - 2)), progress, w)
    out[#out + 1] = ""
    local current = nil
    for _, it in ipairs(plan.items) do if not it.done then current = it; break end end
    for _, row in ipairs(plan.rows) do
      if row.kind == "item" then
        local pad = string.rep("  ", row.depth)
        local mark, style = "○", ""
        if row.done then mark, style = "✓", C.dim
        elseif row == current then mark, style = "▶", C.bold .. C.yellow end
        local lines = wrap(row.text, w - #pad - 2)
        for i, l in ipairs(lines) do
          local lead = i == 1 and (row.done and paint(C.green, mark) or paint(style, mark)) or " "
          out[#out + 1] = pad .. lead .. " " .. paint(style, l)
        end
      elseif row.kind == "heading" then
        out[#out + 1] = paint(C.bold, fit(row.text, w))
      else
        for _, l in ipairs(wrap(row.text, w)) do out[#out + 1] = paint(C.dim, l) end
      end
    end
  else
    out[#out + 1] = paint(C.bold, "Plan")
    out[#out + 1] = paint(C.dim, "No plan for this session yet.")
  end

  -- Activity: whatever room is left, at least a few rows.
  local room = h - #out - 2
  if room < 6 then
    while #out > math.max(h - 8, 2) do table.remove(out) end
    room = h - #out - 2
  end
  out[#out + 1] = ""
  if not pid then
    out[#out + 1] = rule("Claude", w, C.dim)
    out[#out + 1] = paint(C.dim, "No Claude running in that terminal.")
  else
    local name = (type(session) == "table" and session.name) or "Claude"
    local state = claude_state() or (type(session) == "table" and session.status) or "?"
    out[#out + 1] = rule(fit(name, w - #state - 9) .. " · " .. state, w, STATE_STYLE[state] or C.dim)
    local act = {}
    if tr.asked then
      local lines = wrap(tr.asked.text, w - 6)
      for i = 1, math.min(#lines, 2) do
        local l = lines[i]
        if i == 2 and #lines > 2 then l = fit(l .. " …", w - 6) end
        act[#act + 1] = (i == 1 and paint(C.blue, "you ") or "    ") .. "  " .. l
      end
    end
    if tr.said then
      local lines = wrap(tr.said.text, w - 2)
      for i = 1, math.min(#lines, 4) do act[#act + 1] = paint(C.magenta, i == 1 and "› " or "  ") .. lines[i] end
    end
    act[#act + 1] = ""
    -- Tool names in a column as wide as the longest shown, at most 11.
    local nw = 4
    for i = #tr.calls, math.max(#tr.calls - h, 1), -1 do nw = math.max(nw, math.min(len(tr.calls[i].name), 11)) end
    for i = #tr.calls, 1, -1 do
      local c = tr.calls[i]
      local name = fit(c.name, nw)
      act[#act + 1] = paint(C.dim, clock(c.at)) .. " " .. paint(C.cyan, name) .. string.rep(" ", nw - len(name) + 1)
        .. paint(C.dim, fit(c.what, math.max(w - 9 - nw, 4)))
    end
    for i = 1, math.min(#act, h - #out) do out[#out + 1] = act[i] end
  end
  draw(out, h)
end

rex.every(2, render)
render()
