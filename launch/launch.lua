-- Rex actions that open a Claude Code session for a piece of work: a link or
-- ticket on the clipboard, or an investigation picked from a list. Each item
-- gets its own Rex session, and opening the same item again goes back to it.
--
--   claude_open          read the clipboard (or ask), match it against routes,
--                        and open the session the matching route describes
--   claude_investigate   pick an investigation template, fill in its inputs,
--                        and open a session with the resulting prompt
--
-- Usage, in init.lua next to this file:
--
--   require("launch").setup{
--     open_key = "ctrl+space>o",
--     investigate_key = "ctrl+space>i",
--
--     -- Where sessions start: a folder and the command typed into a shell
--     -- there. Claude's first message is typed once it reports it's ready, so
--     -- a command such as `mise run claude` that can't take one still works.
--     workspaces = {
--       data = { dir = "~/code/data-tools", command = "mise run claude" },
--       notes = { dir = "~/notes", command = "claude --model opus" },
--     },
--
--     -- Clipboard routes, tried in order. `match` is a Lua pattern; {0} is the
--     -- whole match and {1}, {2}... its captures. A route either hands the match
--     -- to another action (`action`, `arg`), or opens `workspace` with `prompt`
--     -- (or lets you pick one of `choices`, each a { title, prompt }).
--     -- `workspace` can be a list to pick from. `label` names the session.
--     routes = {
--       { match = "https://github%.com/[%w._-]+/[%w._-]+/pull/%d+",
--         action = "claude_review", arg = "pr" },
--       { match = "(TICKET%-%d+)", workspace = "data", label = "{1}",
--         prompt = "Look at ticket {1}" },
--     },
--
--     -- Investigation templates. Each input is asked for in turn; a `window`
--     -- input offers time windows and fills in times in `timezones`, and a
--     -- `choices` input offers its list (you can type something else). Each
--     -- one is also a palette entry, "Claude: <title>"; `key` (optional)
--     -- starts it directly.
--     investigations = {
--       { title = "Errors for a customer project", workspace = "data",
--         inputs = { { name = "ref", title = "Project ref" }, { name = "window", window = true } },
--         label = "inv {ref}", prompt = "/debug-project {ref}: errors in {window}" },
--     },
--     timezones = { { "UTC", 0 } },   -- { name, hours from UTC }
--     -- The time windows a `window` input offers: { id, seconds, words }.
--     windows = { { "1h", 3600, "the last hour" }, { "24h", 86400, "the last 24 hours" } },
--   }
--
-- Needs: the rex command (found in the Rex app, Homebrew, /usr/local/bin,
-- /usr/bin or ~/.local/bin; set `rex` to its path otherwise), and a command that prints the clipboard: `clipboard`,
-- default { "pbpaste" } (macOS).

local M = {}

local TERM = "com.superlogical.terminal"
local SHELL = "com.superlogical.terminal.shell"
local HOME = os.getenv("HOME") or ""

local opts = {
  open_key = nil,
  investigate_key = nil,
  workspaces = {},
  routes = {},
  investigations = {},
  timezones = { { "UTC", 0 } },
  windows = {
    { "15m", 900, "the last 15 minutes" }, { "1h", 3600, "the last hour" },
    { "6h", 21600, "the last 6 hours" }, { "24h", 86400, "the last 24 hours" },
    { "7d", 604800, "the last 7 days" },
  },
  clipboard = { "pbpaste" },
  path = {},
  rex = nil,
}

-- Helpers --------------------------------------------------------------------

local function expand(path)
  if path == "~" then return HOME end
  return (path:gsub("^~/", HOME .. "/"))
end

local function trim(s)
  return (s:gsub("^%s+", ""):gsub("%s+$", ""))
end

-- Rex runs actions with only the system folders on PATH. Every command here
-- gets a fuller one; setup's `path` adds folders in front.
local function search_path()
  local dirs = {}
  for _, d in ipairs(opts.path) do dirs[#dirs + 1] = expand(d) end
  for _, d in ipairs{ "/opt/homebrew/bin", "/usr/local/bin", HOME .. "/.local/bin",
      HOME .. "/bin", "/usr/bin", "/bin", "/usr/sbin", "/sbin" } do
    dirs[#dirs + 1] = d
  end
  return table.concat(dirs, ":")
end

local function with_path(o)
  o = o or {}
  o.env = o.env or {}
  if o.env.PATH == nil then o.env.PATH = search_path() end
  return o
end

local function run(argv, o) return rex.exec(argv, with_path(o)) end

-- The rex command. Actions don't have the Rex app's folder on PATH.
local function rex_cli()
  local candidates = {
    HOME .. "/Library/Application Support/com.superlogical.rex/RexServer/Versions/Current/Rex Server.app/Contents/MacOS/rex",
    "/opt/homebrew/bin/rex", "/usr/local/bin/rex", "/usr/bin/rex", HOME .. "/.local/bin/rex",
  }
  if opts.rex then table.insert(candidates, 1, opts.rex) end
  for _, p in ipairs(candidates) do
    local r = run{ "test", "-x", expand(p) }
    if r and r.ok then return expand(p) end
  end
  error("can't find the rex command; set `rex` in launch.setup to its path", 0)
end

-- Fill {name} placeholders from a table.
local function fill(template, values)
  return (template:gsub("{([%w_]+)}", function(k)
    local v = values[k] or values[tonumber(k)]
    return v ~= nil and tostring(v) or "{" .. k .. "}"
  end))
end

-- Show a session in the app whose key or palette ran the action. From
-- `rex do` the app only accepts actions with Remote Control on, so don't ask.
local function show_session(ctx, session_id)
  if ctx.origin ~= "key" and ctx.origin ~= "palette" then return end
  pcall(rex.client.queue, "session.select", { session_id = session_id })
end

-- The session with a tab labelled `label`, if any. Tab labels are used because
-- a Claude that's told to name its Rex session renames the session.
local function session_with_tab(label)
  local list = rex.call("session.attach_all", { event_scope = "session" })
  for _, s in ipairs((list and list.sessions) or {}) do
    local view = rex.session.view{ session_id = s.session_id }
    for _, w in ipairs((view and view.windows) or {}) do
      if w.label == label then return s.session_id end
    end
  end
end

-- Typing the first message --------------------------------------------------

-- Run detached by `rex do -e`: waits until the Claude in a block reports it's
-- idle, then types the prompt and presses Return. An action can't wait that
-- long itself. In events a Claude's own record has id "", in program_status
-- it has none, so both count.
local TYPER = [[
local TERM = "com.superlogical.terminal"
local function own(id) return id == nil or id == "" end
local function ready()
  local st = rex.block.call(TERM, "program_status", { block_id = rex.args.block })
  for _, r in ipairs((st and st.records) or {}) do
    if own(r.id) and r.effective_app == "claude-code" and r.state == "idle" then return true end
  end
end
if not ready() then
  local ev = rex.wait("terminal.program_status_changed", function(ev, ctx)
    return ctx.block_id == rex.args.block and own(ev.id) and ev.record ~= nil
      and ev.record.effective_app == "claude-code" and ev.record.state == "idle"
  end, 900)
  if ev == nil then return end
end
rex.block.call(TERM, "write", { block_id = rex.args.block, data = rex.args.prompt })
if rex.args.send ~= false then
  rex.sleep(0.2)
  rex.block.call(TERM, "write", { block_id = rex.args.block, data = "\r" })
end
]]

-- Open `workspace` in a new session for `item`, and type `prompt` into its
-- Claude once it's ready (and press Return unless `send` is false). If a
-- session for this workspace and item is already open, go back to it instead.
local function open_session(ctx, workspace, item, prompt, send)
  local ws = opts.workspaces[workspace]
  if ws == nil then error("no workspace named " .. workspace .. " in workspaces", 0) end
  local tab = (workspace .. " " .. item):sub(1, 128)

  local existing = session_with_tab(tab)
  if existing then
    show_session(ctx, existing)
    return { session_id = existing, existing = true }
  end

  local rex_path = rex_cli()
  local s, err = rex.call("session.create", {
    label = item:sub(1, 128),
    initial_windows = { {
      window_label = tab,
      layout = { block = { flavor = SHELL, label = workspace,
        options = { cwd = expand(ws.dir), initial_input = ws.command .. "\r" } } },
    } },
  })
  if s == nil then error(err, 0) end
  local block = s.initial_windows[1].block_ids[1]

  if prompt and prompt ~= "" then
    local h, serr = rex.exec.start({ rex_path, "do", "-s", s.session_id, "-e", TYPER,
      "block=" .. block, "prompt=" .. prompt, "send=" .. tostring(send ~= false) }, with_path{ detach = true, stdout = false, stderr = false })
    if h == nil then error("couldn't start the prompt typer: " .. tostring(serr), 0) end
  end
  show_session(ctx, s.session_id)
  return { session_id = s.session_id, block_id = block, prompt = prompt }
end

local function pick_workspace(workspaces)
  if type(workspaces) == "string" then return workspaces end
  local items = {}
  for _, name in ipairs(workspaces) do
    local ws = opts.workspaces[name]
    items[#items + 1] = { id = name, title = name, subtitle = ws and ws.dir, icon = "folder" }
  end
  return rex.ui.pick{ title = "Open in", items = items }
end

-- For other workflows: open a workspace for an item with a given prompt.
rex.action{
  name = "claude_launch",
  title = "Claude: Launch in Workspace",
  description = "Open a workspace's Claude session for an item, with a first message.",
  category = "Claude",
  args = {
    workspace = "string",
    item = "string",        -- names the session; the same item reuses it
    prompt = "string?",
    send = "boolean?",      -- false: type the prompt but don't press Return
  },
  run = function(ctx, args)
    return open_session(ctx, args.workspace, args.item, args.prompt, args.send)
  end,
}

-- Clipboard router -----------------------------------------------------------

-- The first route that matches text, with its {0}, {1}... values.
local function match_route(text)
  for _, route in ipairs(opts.routes) do
    local found = { text:find(route.match) }
    if found[1] then
      local values = { [0] = text:sub(found[1], found[2]) }
      for i = 3, #found do values[i - 2] = found[i] end
      values["0"] = values[0]
      for i = 1, #found - 2 do values[tostring(i)] = values[i] end
      return route, values
    end
  end
end

rex.action{
  name = "claude_open",
  title = "Claude: Open from Clipboard…",
  description = "Open the right Claude session for a link or ticket on the clipboard.",
  category = "Claude",
  args = {
    text = "string?",       -- use this instead of the clipboard
    choice = "integer?",    -- for routes with choices: which one, skipping the picker
    dry_run = "boolean?",   -- only say what it would do
  },
  run = function(ctx, args)
    local text = args.text
    local route, values
    if text == nil then
      local clip = run(opts.clipboard)
      text = clip and clip.ok and trim(clip.stdout) or ""
    end
    route, values = match_route(text)
    if route == nil and args.text == nil then
      text = rex.ui.input{ title = "Open", placeholder = "Paste a link or ticket" }
      if text == nil then return end
      route, values = match_route(trim(text))
    end
    if route == nil then error("nothing in the routes matches: " .. text:sub(1, 80), 0) end

    if route.action then
      local call = { [route.arg or "text"] = values[0] }
      if args.dry_run then return { action = route.action, args = call } end
      local r, err = rex.invoke(route.action, call)
      if r == nil and err then error(err, 0) end
      return r
    end

    local prompt = route.prompt
    if route.choices then
      local pick = args.choice
      if pick == nil then
        local items = {}
        for i, c in ipairs(route.choices) do items[#items + 1] = { id = tostring(i), title = fill(c.title, values) } end
        local id = rex.ui.pick{ title = fill(route.label or "{0}", values), items = items }
        if id == nil then return end
        pick = tonumber(id)
      end
      prompt = route.choices[pick].prompt
    end
    prompt = prompt and fill(prompt, values)
    local item = fill(route.label or "{0}", values)
    if args.dry_run then
      return { workspace = route.workspace, item = item, prompt = prompt }
    end
    local workspace = pick_workspace(route.workspace)
    if workspace == nil then return end
    return open_session(ctx, workspace, item, prompt)
  end,
}

-- Investigations -------------------------------------------------------------

-- "the last hour (since 17:52 UTC, 12:52 New York)"
local function describe_window(seconds, words)
  local since = os.time() - seconds
  local times = {}
  for _, tz in ipairs(opts.timezones) do
    times[#times + 1] = os.date("!%H:%M", since + tz[2] * 3600) .. " " .. tz[1]
  end
  return words .. " (since " .. table.concat(times, ", ") .. ")"
end

local function ask_input(input)
  if input.choices then
    local items = {}
    for _, c in ipairs(input.choices) do items[#items + 1] = { id = c, title = c } end
    local v = rex.ui.pick{ title = input.title or input.name, placeholder = "Pick one, or type your own",
      items = items, allow_other = true }
    if type(v) == "table" then return v.text end
    return v
  end
  if input.window then
    local items = {}
    for _, w in ipairs(opts.windows) do items[#items + 1] = { id = w[1], title = w[3], icon = "clock" } end
    local id = rex.ui.pick{ title = input.title or "Time window", items = items, allow_other = true }
    if id == nil then return nil end
    if type(id) == "table" then return id.text end
    for _, w in ipairs(opts.windows) do
      if w[1] == id then return describe_window(w[2], w[3]) end
    end
  end
  return rex.ui.input{ title = input.title or input.name, placeholder = input.placeholder,
    value = input.value }
end

local function investigate(ctx, args)
  local index = args.template
  if index == nil then
    local items = {}
    for i, inv in ipairs(opts.investigations) do
      items[#items + 1] = { id = tostring(i), title = inv.title, subtitle = inv.workspace, icon = "database" }
    end
    local id = rex.ui.pick{ title = "Investigate", placeholder = "Filter", items = items }
    if id == nil then return end
    index = tonumber(id)
  end
  local inv = opts.investigations[index]
  if inv == nil then error("no investigation " .. tostring(index), 0) end

  local values = {}
  for k, v in pairs(args.values or {}) do values[k] = v end
  for _, input in ipairs(inv.inputs or {}) do
    if values[input.name] == nil then
      if input.window and args.values and args.values[input.name .. "_seconds"] then
        values[input.name] = describe_window(args.values[input.name .. "_seconds"], "the window")
      else
        local v = ask_input(input)
        if v == nil then return end
        values[input.name] = v
      end
    end
  end
  local prompt = fill(inv.prompt, values)
  local item = fill(inv.label or inv.title, values)
  if args.dry_run then return { workspace = inv.workspace, item = item, prompt = prompt } end
  return open_session(ctx, inv.workspace, item, prompt)
end

rex.action{
  name = "claude_investigate",
  title = "Claude: Start Investigation…",
  description = "Pick an investigation, fill in its details, and open a Claude session for it.",
  category = "Claude",
  args = {
    template = "integer?",   -- which investigation, skipping the picker
    values = "object?",      -- input values by name, skipping those questions
    dry_run = "boolean?",
  },
  run = investigate,
}

-- Each investigation also gets an action of its own, so the command palette
-- lists it by its title (with its key, if it has one).
local function investigation_action(i, inv)
  local slug = inv.title:lower():gsub("[^%w]+", "_"):gsub("^_+", ""):gsub("_+$", "")
  local name = "claude_investigate_" .. (slug ~= "" and slug or tostring(i))
  rex.action{
    name = name,
    title = "Claude: " .. inv.title,
    description = "Start the \"" .. inv.title .. "\" investigation in " .. inv.workspace .. ".",
    category = "Claude",
    args = { values = "object?", dry_run = "boolean?" },
    run = function(ctx, args)
      return investigate(ctx, { template = i, values = args.values, dry_run = args.dry_run })
    end,
  }
  return name
end

-- Setup ----------------------------------------------------------------------

local KNOWN = {
  open_key = true, investigate_key = true, workspaces = true, routes = true,
  investigations = true, timezones = true, windows = true, clipboard = true,
  path = true, rex = true,
}

function M.setup(user)
  for k, v in pairs(user or {}) do
    if not KNOWN[k] then error("launch.setup: unknown option " .. k, 2) end
    opts[k] = v
  end
  if opts.open_key then rex.bind(opts.open_key, "claude_open") end
  if opts.investigate_key then rex.bind(opts.investigate_key, "claude_investigate") end
  local names = {}
  for i, inv in ipairs(opts.investigations) do
    if type(inv.title) ~= "string" or inv.title == "" then
      error("launch.setup: investigation " .. i .. " needs a title", 2)
    end
    local name = investigation_action(i, inv)
    if names[name] then error("launch.setup: two investigations are titled \"" .. inv.title .. "\"", 2) end
    names[name] = true
    if inv.key then rex.bind(inv.key, name) end
  end
  return M
end

return M
