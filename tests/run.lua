-- Tests for lua/claude-code with a fake `kugutsu` global. Run from the repository root:
--   lua tests/run.lua
package.path = "./lua/?.lua;./lua/?/init.lua;" .. package.path

-- Fake Kugutsu API ---------------------------------------------------------------------------
-- Checks what the plugin passes like Kugutsu does (README "Views" and "Chat views"), so a shape
-- Kugutsu rejects fails here too.

local function no_newline(value, path)
  assert(type(value) == "string" and value ~= "", path .. " must be a non-empty string")
  assert(not value:find("\n"), path .. " must not contain a newline")
end

local function optional_string(value, path)
  assert(value == nil or type(value) == "string", path .. " must be a string")
end

local function check_links(links, path)
  if links == nil then
    return
  end
  local seen = {}
  for i, label in ipairs(links) do
    no_newline(label, string.format("%s[%d]", path, i))
    assert(not seen[label], path .. " repeats " .. label)
    seen[label] = true
  end
end

local ITEM_KEYS = {
  user = { type = true, text = true, attachments = true },
  assistant = { type = true, text = true },
  tool = { type = true, name = true, summary = true, status = true, output = true, links = true },
  diff = { type = true, path = true, old = true, new = true, line = true, links = true },
  todo = { type = true, items = true },
}
local TOOL_STATUS = { running = true, done = true, error = true }
local TODO_STATUS = { pending = true, in_progress = true, done = true }

local function check_item(item, path)
  local keys = ITEM_KEYS[item.type]
  assert(keys, path .. ".type is unknown: " .. tostring(item.type))
  for key in pairs(item) do
    assert(keys[key], path .. ": unknown key " .. tostring(key))
  end
  if item.type == "user" or item.type == "assistant" then
    assert(type(item.text) == "string", path .. ".text must be a string")
    for i, name in ipairs(item.attachments or {}) do
      no_newline(name, string.format("%s.attachments[%d]", path, i))
    end
  elseif item.type == "tool" then
    no_newline(item.name, path .. ".name")
    if item.summary ~= nil then
      no_newline(item.summary, path .. ".summary")
    end
    assert(item.status == nil or TOOL_STATUS[item.status], path .. ".status is invalid")
    optional_string(item.output, path .. ".output")
    check_links(item.links, path .. ".links")
  elseif item.type == "diff" then
    no_newline(item.path, path .. ".path")
    assert(type(item.old) == "string" and type(item.new) == "string", path .. ": old/new")
    check_links(item.links, path .. ".links")
  elseif item.type == "todo" then
    for i, todo in ipairs(item.items) do
      no_newline(todo.text, string.format("%s.items[%d].text", path, i))
      assert(todo.status == nil or TODO_STATUS[todo.status], path .. ": todo status")
    end
  end
end

local fake

local View = {}
View.__index = View

function View:call(name, ...)
  table.insert(self.calls, { name = name, args = { ... } })
end

function View:set_title(text)
  self.title = text
end

function View:set_agent(agent)
  if agent ~= nil then
    no_newline(agent.kind, "agent.kind")
    assert(
      agent.state == "working" or agent.state == "blocked" or agent.state == "idle",
      "agent.state is invalid: " .. tostring(agent.state)
    )
  end
  self.agent = agent
end

function View:close()
  if self.closed then
    return
  end
  self.closed = true
  if self.opts.on_close then
    self.opts.on_close()
  end
end

function View:set_header(header)
  if header ~= nil then
    no_newline(header.title, "header.title")
    assert(header.context == nil or (header.context >= 0 and header.context <= 1), "context")
    check_links(header.links, "header.links")
  end
  self.header = header
end

function View:append(item)
  check_item(item, "item")
  self.next_id = self.next_id + 1
  local copy = {}
  for key, value in pairs(item) do
    copy[key] = value
  end
  self.items[self.next_id] = copy
  table.insert(self.order, self.next_id)
  return self.next_id
end

function View:update(id, fields)
  local item = assert(self.items[id], "unknown item id " .. tostring(id))
  assert(fields.type == nil, "type cannot change")
  local merged = {}
  for key, value in pairs(item) do
    merged[key] = value
  end
  for key, value in pairs(fields) do
    merged[key] = value
  end
  check_item(merged, "update")
  self.items[id] = merged
end

function View:set_working(working)
  if working ~= nil then
    no_newline(working.label, "working.label")
  end
  self.working = working
end

function View:ask(request, callback)
  no_newline(request.title, "ask.title")
  assert(#request.options >= 1 and #request.options <= 9, "ask: 1 to 9 options")
  for i, option in ipairs(request.options) do
    no_newline(option.label, string.format("ask.options[%d].label", i))
    -- Kugutsu draws a description under the label; it must not be empty.
    assert(
      option.description == nil
        or (type(option.description) == "string" and option.description:match("%S")),
      string.format("ask.options[%d].description must be a non-empty string", i)
    )
  end
  self.next_ask = self.next_ask + 1
  local id = self.next_ask
  -- Like Kugutsu, an answered request goes away and its callback is called once.
  self.asks[id] = {
    request = request,
    callback = function(...)
      assert(self.asks[id], "answered twice")
      self.asks[id] = nil
      callback(...)
    end,
  }
  return id
end

function View:cancel_ask(id)
  self.asks[id] = nil
end

function View:set_completions(trigger, items)
  assert(trigger == "/" or trigger == "@", "trigger")
  for i, entry in ipairs(items or {}) do
    local label = type(entry) == "table" and entry.label or entry
    no_newline(label, string.format("completions[%d]", i))
    assert(label:sub(1, 1) ~= trigger, "label should not include the trigger")
  end
  self.completions[trigger] = items
end

local DROPDOWN_KEYS = { id = true, options = true, selected = true, key = true, cycle_key = true }
local OPTION_KEYS = { value = true, label = true }

function View:set_dropdowns(dropdowns)
  local ids, keys = {}, {}
  for _, dropdown in ipairs(dropdowns or {}) do
    no_newline(dropdown.id, "dropdown.id")
    assert(not ids[dropdown.id], "dropdown id repeats")
    ids[dropdown.id] = true
    for key in pairs(dropdown) do
      assert(DROPDOWN_KEYS[key], "dropdown: unknown key " .. tostring(key))
    end
    assert(#dropdown.options >= 1, "dropdown needs options")
    local values, found = {}, dropdown.selected == nil
    for _, option in ipairs(dropdown.options) do
      if type(option) == "table" then
        for key in pairs(option) do
          assert(OPTION_KEYS[key], "dropdown option: unknown key " .. tostring(key))
        end
      end
      local value = type(option) == "table" and option.value or option
      no_newline(value, "dropdown option value")
      assert(not values[value], "dropdown value repeats: " .. value)
      values[value] = true
      found = found or value == dropdown.selected
    end
    assert(found, "selected is not an option: " .. tostring(dropdown.selected))
    for _, key in ipairs({ dropdown.key, dropdown.cycle_key }) do
      assert(not keys[key], "dropdown key repeats")
      keys[key] = true
    end
  end
  self.dropdowns = dropdowns
end

local function new_view(opts)
  return setmetatable({
    opts = opts,
    calls = {},
    items = {},
    order = {},
    next_id = 0,
    asks = {},
    next_ask = 0,
    completions = {},
  }, View)
end

local function reset()
  fake = { views = {}, procs = {}, commands = {}, sent = {}, decode = {}, pane_cwd = nil }
  kugutsu = {
    pane = {
      cwd = function(...)
        assert(select("#", ...) == 0, "pane.cwd takes no arguments")
        return fake.pane_cwd
      end,
    },
    view = {
      open = function(opts)
        assert(opts.kind == "chat" or opts.kind == "terminal", "kind")
        if opts.kind == "chat" then
          assert(opts.cmd == nil and opts.cwd == nil, "cmd/cwd only for terminal views")
        else
          for _, key in ipairs({ "on_submit", "on_interrupt", "on_link", "on_select" }) do
            assert(opts[key] == nil, key .. " only for chat views")
          end
        end
        local view = new_view(opts)
        table.insert(fake.views, view)
        return view
      end,
    },
    process = {
      spawn = function(cmd, opts)
        local proc = { cmd = cmd, opts = opts, written = {} }
        function proc:write(text)
          assert(not self.killed, "write after kill")
          table.insert(self.written, text)
        end
        function proc:kill()
          self.killed = true
        end
        table.insert(fake.procs, proc)
        return proc
      end,
    },
    system = function(cmd, callback)
      table.insert(fake.commands, { cmd = cmd, callback = callback })
    end,
    json = {
      -- The fake has no JSON parser: encode records the table, decode looks lines up.
      encode = function(value)
        table.insert(fake.sent, value)
        return "<json " .. #fake.sent .. ">"
      end,
      decode = function(line)
        local value = fake.decode[line]
        if value == nil then
          error("invalid JSON")
        end
        return value
      end,
    },
  }
  for name in pairs(package.loaded) do
    if name:match("^claude%-code") then
      package.loaded[name] = nil
    end
  end
end

-- Feeds a decoded message to the process's stdout callback.
local next_line = 0
local function emit(proc, message)
  next_line = next_line + 1
  local line = "line " .. next_line
  fake.decode[line] = message
  proc.opts.on_stdout(line)
end

local function last_sent()
  return fake.sent[#fake.sent]
end

local function items_of(view, kind)
  local found = {}
  for _, id in ipairs(view.order) do
    if view.items[id].type == kind then
      found[#found + 1] = view.items[id]
    end
  end
  return found
end

local function only_ask(view)
  local id, ask = next(view.asks)
  assert(id and next(view.asks, id) == nil, "expected exactly one ask")
  return ask, id
end

-- Opens a session and answers `initialize`.
local function open(opts)
  local plugin = require("claude-code")
  plugin.setup(opts)
  local session = plugin.new_tab()
  local view, proc = fake.views[#fake.views], fake.procs[#fake.procs]
  local init = fake.sent[1]
  emit(proc, {
    type = "control_response",
    response = {
      subtype = "success",
      request_id = init.request_id,
      response = {
        commands = { { name = "compact", description = "Clear history\nbut keep a summary" } },
        models = {
          { value = "default", displayName = "Default", supportsAutoMode = true },
          { value = "sonnet", displayName = "Sonnet" },
        },
        current_permission_mode = "default",
      },
    },
  })
  return session, view, proc
end

-- Tests --------------------------------------------------------------------------------------

local tests = {}
local function test(name, fn)
  table.insert(tests, { name = name, fn = fn })
end

local function eq(actual, expected, what)
  if actual ~= expected then
    error(
      string.format(
        "%s: expected %s, got %s",
        what or "value",
        tostring(expected),
        tostring(actual)
      ),
      2
    )
  end
end

test("args add the stream-json flags and the options", function()
  local protocol = require("claude-code.protocol")
  local argv = protocol.args({
    cmd = { "bunx", "claude" },
    model = "sonnet",
    permission_mode = "plan",
    resume = "abc",
    args = { "--add-dir", "/x" },
  })
  local joined = table.concat(argv, " ")
  eq(
    joined,
    "bunx claude -p --verbose --input-format stream-json --output-format stream-json"
      .. " --permission-prompt-tool stdio --model sonnet --permission-mode plan --resume abc --add-dir /x",
    "argv"
  )
  eq(
    table.concat(protocol.args({ cmd = { "claude" }, continue = true }), " "):match("%-%-continue$"),
    "--continue",
    "continue"
  )
end)

test("new_tab opens a chat view, starts claude and sends initialize", function()
  local plugin = require("claude-code")
  plugin.setup({ cwd = "/work/repo" })
  plugin.new_tab()
  local view, proc = fake.views[1], fake.procs[1]
  eq(view.opts.kind, "chat", "kind")
  eq(view.opts.title, "Claude Code", "title")
  eq(proc.cmd[1], "claude", "program")
  eq(proc.opts.cwd, "/work/repo", "cwd")
  eq(fake.sent[1].type, "control_request", "first message")
  eq(fake.sent[1].request.subtype, "initialize", "initialize")
  eq(view.header.title, "New session", "header")
  eq(view.dropdowns[1].id, "mode", "mode dropdown")
  -- git branch and files
  eq(fake.commands[1].cmd[4], "rev-parse", "branch command")
  fake.commands[1].callback({ code = 0, stdout = "main\n", stderr = "" })
  eq(view.header.branch, "main", "branch")
  fake.commands[2].callback({ code = 0, stdout = "a.rs\nsrc/b.rs\n", stderr = "" })
  eq(#view.completions["@"], 2, "files")
end)

test("without cwd, a session starts in the active pane's directory", function()
  local plugin = require("claude-code")
  fake.pane_cwd = "/work/pane"
  plugin.new_tab()
  eq(fake.procs[1].opts.cwd, "/work/pane", "active pane")
  plugin.new_tab({ cwd = "/work/given" })
  eq(fake.procs[2].opts.cwd, "/work/given", "cwd wins")
  fake.pane_cwd = nil
  plugin.new_tab()
  eq(fake.procs[3].opts.cwd, os.getenv("PWD"), "fallback")
  kugutsu.pane = nil
  plugin.new_tab()
  eq(fake.procs[4].opts.cwd, os.getenv("PWD"), "older Kugutsu")
end)

test("setup rejects unknown and mistyped options", function()
  local plugin = require("claude-code")
  assert(not pcall(plugin.setup, { cmdd = { "claude" } }))
  assert(not pcall(plugin.setup, { cmd = "claude" }))
  assert(not pcall(plugin.setup, { cmd = {} }))
  assert(not pcall(plugin.setup, { max_files = 0 }))
  assert(pcall(plugin.setup, { cmd = { "claude" }, model = "opus" }))
end)

test("initialize fills / completions and the dropdowns", function()
  local _, view = open()
  local commands = view.completions["/"]
  eq(commands[1].label, "compact", "command")
  eq(commands[1].detail, "Clear history", "detail is one line")
  eq(#view.dropdowns, 2, "dropdowns")
  eq(view.dropdowns[2].id, "model", "model dropdown")
  eq(view.dropdowns[2].selected, "default", "model selected")
  eq(view.dropdowns[1].cycle_key, "shift-tab", "mode cycles with shift-tab")
end)

test("auto mode is offered only for models that support it", function()
  local _, view = open()
  local function offers_auto()
    for _, option in ipairs(view.dropdowns[1].options) do
      if option.value == "auto" then
        return true
      end
    end
    return false
  end
  assert(offers_auto(), "default model offers auto mode")
  view.opts.on_select("model", "sonnet")
  assert(not offers_auto(), "sonnet does not")
  view.opts.on_select("model", "default")
  assert(offers_auto(), "back again")
  view.opts.on_select("mode", "auto")
  eq(last_sent().request.mode, "auto", "auto mode request")
end)

test("submit appends the message, sends it with mentions and reports working", function()
  local _, view, proc = open()
  view.opts.on_submit("fix the scroll", { { label = "scroll.rs", value = "src/scroll.rs" } })
  local user = items_of(view, "user")[1]
  eq(user.text, "fix the scroll", "user text")
  eq(user.attachments[1], "scroll.rs", "chip")
  eq(last_sent().type, "user", "sent type")
  eq(last_sent().message.content, "@src/scroll.rs\nfix the scroll", "sent content")
  eq(proc.written[#proc.written]:sub(-1), "\n", "newline")
  eq(view.agent.state, "working", "agent")
  eq(view.working.label, "Thinking", "working")
  eq(view.header.title, "fix the scroll", "header title from the first message")
end)

test("assistant text and tools become items, and results finish them", function()
  local _, view, proc = open({ cwd = "/work/repo" })
  view.opts.on_submit("hi", {})
  emit(proc, { type = "system", subtype = "init", session_id = "s1", model = "claude-sonnet" })
  emit(proc, {
    type = "assistant",
    message = {
      content = {
        { type = "text", text = "Looking at `scroll.rs`." },
        {
          type = "tool_use",
          id = "t1",
          name = "Read",
          input = { file_path = "/work/repo/src/scroll.rs" },
        },
      },
      usage = { input_tokens = 10, cache_read_input_tokens = 1990, cache_creation_input_tokens = 0 },
    },
  })
  eq(items_of(view, "assistant")[1].text, "Looking at `scroll.rs`.", "assistant")
  local tool = items_of(view, "tool")[1]
  eq(tool.name, "Read", "tool name")
  eq(tool.summary, "src/scroll.rs", "relative path")
  eq(view.working.label, "Read", "working shows the tool")
  emit(proc, {
    type = "user",
    message = {
      content = {
        {
          type = "tool_result",
          tool_use_id = "t1",
          content = { { type = "text", text = "210 lines" } },
        },
      },
    },
  })
  eq(items_of(view, "tool")[1].status, "done", "status")
  eq(items_of(view, "tool")[1].output, "210 lines", "output")
  emit(proc, {
    type = "result",
    subtype = "success",
    is_error = false,
    modelUsage = { ["claude-sonnet"] = { contextWindow = 10000 } },
  })
  eq(view.working, nil, "working hidden")
  eq(view.agent.state, "idle", "idle")
  eq(view.header.context, 0.2, "context")
end)

test("subagent messages are not shown", function()
  local _, view, proc = open()
  emit(proc, {
    type = "assistant",
    parent_tool_use_id = "task1",
    message = { content = { { type = "text", text = "inside" } } },
  })
  eq(#items_of(view, "assistant"), 0, "hidden")
end)

test("edits become diffs, TodoWrite one checklist updated in place", function()
  local _, view, proc = open({ cwd = "/r" })
  emit(proc, {
    type = "assistant",
    message = {
      content = {
        {
          type = "tool_use",
          id = "e1",
          name = "Edit",
          input = { file_path = "/r/a.rs", old_string = "a", new_string = "b" },
        },
        {
          type = "tool_use",
          id = "w1",
          name = "Write",
          input = { file_path = "/r/new.rs", content = "x" },
        },
        {
          type = "tool_use",
          id = "td1",
          name = "TodoWrite",
          input = { todos = { { content = "Fix", activeForm = "Fixing", status = "in_progress" } } },
        },
        {
          type = "tool_use",
          id = "td2",
          name = "TodoWrite",
          input = { todos = { { content = "Fix", activeForm = "Fixing", status = "completed" } } },
        },
      },
    },
  })
  local diffs = items_of(view, "diff")
  eq(#diffs, 2, "diffs")
  eq(diffs[1].path, "a.rs", "diff path")
  eq(diffs[2].old, "", "write is a diff from nothing")
  local todos = items_of(view, "todo")
  eq(#todos, 1, "one checklist")
  eq(todos[1].items[1].status, "done", "updated")
  eq(todos[1].items[1].text, "Fix", "completed shows content")
  -- A failed edit shows as its own row
  emit(proc, {
    type = "user",
    message = {
      content = {
        { type = "tool_result", tool_use_id = "e1", is_error = true, content = "String not found" },
      },
    },
  })
  eq(items_of(view, "tool")[1].status, "error", "failure row")
end)

test("Open in editor runs the editor on the absolute path", function()
  local _, view, proc = open({ cwd = "/r", editor = { "nvim" } })
  emit(proc, {
    type = "assistant",
    message = {
      content = {
        {
          type = "tool_use",
          id = "e1",
          name = "Edit",
          input = { file_path = "/r/a.rs", old_string = "a", new_string = "b" },
        },
      },
    },
  })
  local id = view.order[#view.order]
  view.opts.on_link(id, "Open in editor")
  local editor = fake.views[#fake.views]
  eq(editor.opts.kind, "terminal", "terminal")
  eq(editor.opts.cmd[1], "nvim", "editor")
  eq(editor.opts.cmd[2], "/r/a.rs", "path")
end)

test("a permission request shows a card, blocks, and answers allow", function()
  local _, view, proc = open({ cwd = "/r" })
  view.opts.on_submit("run tests", {})
  emit(proc, {
    type = "control_request",
    request_id = "p1",
    request = {
      subtype = "can_use_tool",
      tool_name = "Bash",
      display_name = "Bash",
      input = { command = "cargo test" },
      description = "Runs the tests",
      permission_suggestions = {
        {
          type = "addRules",
          rules = { { toolName = "Bash", ruleContent = "cargo test:*" } },
          behavior = "allow",
          destination = "localSettings",
        },
        { type = "setMode", mode = "acceptEdits", destination = "session" },
        { type = "unknownKind" },
      },
    },
  })
  local ask = only_ask(view)
  eq(view.agent.state, "blocked", "blocked")
  eq(ask.request.input, "cargo test", "command")
  local labels = {}
  for _, option in ipairs(ask.request.options) do
    labels[#labels + 1] = option.label
  end
  eq(
    table.concat(labels, " | "),
    "Allow | Always allow Bash(cargo test:*) in this project | Allow and accept edits for this session"
      .. " | Deny and tell Claude what to do",
    "options"
  )
  eq(ask.request.options[4].message, true, "deny asks for a message")
  ask.callback(1)
  local response = last_sent().response
  eq(response.request_id, "p1", "request id")
  eq(response.response.behavior, "allow", "allow")
  eq(response.response.updatedInput.command, "cargo test", "input passed back")
  eq(response.response.updatedPermissions, nil, "no permissions for a plain allow")
  eq(view.agent.state, "working", "working again")
end)

test("always-allow options send the suggestion, setMode also updates the dropdown", function()
  local _, view, proc = open()
  local suggestion = { type = "setMode", mode = "acceptEdits", destination = "session" }
  emit(proc, {
    type = "control_request",
    request_id = "p2",
    request = {
      subtype = "can_use_tool",
      tool_name = "Write",
      input = { file_path = "/x" },
      permission_suggestions = { suggestion },
    },
  })
  local ask = only_ask(view)
  ask.callback(2)
  eq(last_sent().response.response.updatedPermissions[1], suggestion, "suggestion sent back")
  eq(view.dropdowns[1].selected, "acceptEdits", "mode dropdown follows")
end)

test("deny sends the message, and a cancelled request removes the card", function()
  local _, view, proc = open()
  emit(proc, {
    type = "control_request",
    request_id = "p3",
    request = { subtype = "can_use_tool", tool_name = "Bash", input = { command = "rm -rf x" } },
  })
  local ask = only_ask(view)
  ask.callback(#ask.request.options, "use trash instead")
  eq(last_sent().response.response.behavior, "deny", "deny")
  eq(last_sent().response.response.message, "use trash instead", "message")

  emit(proc, {
    type = "control_request",
    request_id = "p4",
    request = { subtype = "can_use_tool", tool_name = "Bash", input = { command = "ls" } },
  })
  emit(proc, { type = "control_cancel_request", request_id = "p4" })
  eq(next(view.asks), nil, "card removed")
end)

local QUESTIONS = {
  {
    question = "Which color?",
    header = "Color",
    options = { { label = "Red", description = "warm" }, { label = "Blue" } },
    multiSelect = false,
  },
  {
    question = "Which fruit?",
    header = "Fruit",
    options = { { label = "Apple" }, { label = "Banana" } },
    multiSelect = false,
  },
}

local function ask_questions(proc, id, questions)
  emit(proc, {
    type = "control_request",
    request_id = id,
    request = {
      subtype = "can_use_tool",
      tool_name = "AskUserQuestion",
      display_name = "AskUserQuestion",
      input = { questions = questions or QUESTIONS },
      tool_use_id = "toolu_q",
    },
  })
end

-- The asks of a view in the order they were made.
local function asks_in_order(view)
  local ids = {}
  for id in pairs(view.asks) do
    ids[#ids + 1] = id
  end
  table.sort(ids)
  local asks = {}
  for i, id in ipairs(ids) do
    asks[i] = view.asks[id]
  end
  return asks
end

local function labels_of(ask)
  local labels = {}
  for _, option in ipairs(ask.request.options) do
    labels[#labels + 1] = option.label
  end
  return table.concat(labels, " | ")
end

test("AskUserQuestion shows one card per question and answers with the choices", function()
  local _, view, proc = open()
  view.opts.on_submit("ask me", {})
  ask_questions(proc, "q1")
  local asks = asks_in_order(view)
  eq(#asks, 2, "one card per question")
  eq(view.agent.state, "blocked", "blocked")
  eq(asks[1].request.title, "Which color?", "title")
  eq(asks[1].request.tool, nil, "no tool name")
  eq(asks[1].request.input, nil, "no code")
  eq(labels_of(asks[1]), "Red | Blue | Other | Skip", "options")
  -- Options with a description are stacked; Other and Skip always have one.
  eq(asks[1].request.options[1].description, "warm", "description of a choice")
  eq(asks[1].request.options[2].description, nil, "a choice without one")
  assert(asks[1].request.options[3].description, "Other is described")
  assert(asks[1].request.options[4].description, "Skip is described")
  eq(asks[1].request.options[3].message, true, "Other asks for a message")
  eq(asks[1].request.options[4].message, nil, "Skip does not")

  local sent = #fake.sent
  asks[1].callback(2)
  eq(#fake.sent, sent, "nothing sent before every question is answered")
  eq(view.agent.state, "blocked", "still blocked")
  asks[2].callback(3, "Durian")
  local response = last_sent().response
  eq(response.request_id, "q1", "request id")
  eq(response.response.behavior, "allow", "allow")
  eq(response.response.updatedInput.questions, QUESTIONS, "questions passed back")
  eq(response.response.updatedInput.answers["Which color?"], "Blue", "label answer")
  eq(response.response.updatedInput.answers["Which fruit?"], "Durian", "typed answer")
  eq(view.agent.state, "working", "working again")
end)

test("Skip denies the questions and removes the other cards", function()
  local _, view, proc = open()
  view.opts.on_submit("ask me", {})
  ask_questions(proc, "q2")
  local asks = asks_in_order(view)
  asks[1].callback(4)
  eq(last_sent().response.response.behavior, "deny", "deny")
  eq(last_sent().response.request_id, "q2", "request id")
  eq(next(view.asks), nil, "remaining card removed")
  eq(view.agent.state, "working", "not blocked")
end)

test("Other without a message asks the question again", function()
  local _, view, proc = open()
  ask_questions(proc, "q3", { QUESTIONS[1] })
  local sent = #fake.sent
  only_ask(view).callback(3, nil)
  eq(#fake.sent, sent, "nothing sent")
  local again = only_ask(view)
  eq(again.request.title, "Which color?", "same question")
  again.callback(1)
  eq(last_sent().response.response.updatedInput.answers["Which color?"], "Red", "answered")
end)

test("Skip after an answer sends only a deny; other requests keep their cards", function()
  local _, view, proc = open()
  emit(proc, {
    type = "control_request",
    request_id = "p9",
    request = { subtype = "can_use_tool", tool_name = "Bash", input = { command = "ls" } },
  })
  ask_questions(proc, "q6")
  local asks = asks_in_order(view)
  local first = asks[2].callback
  first(1)
  asks[3].callback(4)
  eq(last_sent().response.response.behavior, "deny", "deny")
  eq(last_sent().response.response.updatedInput, nil, "no answers")
  local ask = only_ask(view)
  eq(ask.request.tool, "Bash", "permission card kept")
  eq(view.agent.state, "blocked", "still blocked by the permission card")
end)

test("a re-asked question goes to the end, and stale callbacks are ignored", function()
  local _, view, proc = open()
  ask_questions(proc, "q7")
  local asks = asks_in_order(view)
  asks[1].callback(3, nil)
  asks = asks_in_order(view)
  eq(asks[1].request.title, "Which fruit?", "the next question first")
  eq(asks[2].request.title, "Which color?", "then the re-asked one")

  local stale_id, stale = next(view.asks)
  emit(proc, { type = "control_cancel_request", request_id = "q7" })
  eq(next(view.asks), nil, "cancelled")
  local sent = #fake.sent
  -- A card answered after its request is gone does nothing.
  view.asks[stale_id] = stale
  stale.callback(1)
  eq(#fake.sent, sent, "nothing sent")
end)

test("AskUserQuestion without questions is denied", function()
  local _, view, proc = open()
  ask_questions(proc, "q8", { { header = "no question" } })
  eq(last_sent().response.response.behavior, "deny", "deny")
  eq(last_sent().response.response.message, "No questions to answer.", "message")
  eq(next(view.asks), nil, "no card")
end)

test("question cards go away on cancel and on exit", function()
  local _, view, proc = open()
  ask_questions(proc, "q4")
  emit(proc, { type = "control_cancel_request", request_id = "q4" })
  eq(next(view.asks), nil, "cancelled")
  eq(view.agent.state, "idle", "not blocked")

  ask_questions(proc, "q5")
  proc.opts.on_exit(0)
  eq(next(view.asks), nil, "removed on exit")
end)

test("unknown control requests are answered with an error", function()
  local _, _, proc = open()
  emit(
    proc,
    { type = "control_request", request_id = "h1", request = { subtype = "hook_callback" } }
  )
  eq(last_sent().response.subtype, "error", "error")
  eq(last_sent().response.request_id, "h1", "id")
end)

test("interrupt sends a control request once while working", function()
  local _, view, proc = open()
  view.opts.on_interrupt()
  eq(last_sent().type, "control_request", "nothing to interrupt while idle")
  eq(last_sent().request.subtype, "initialize", "still initialize")
  view.opts.on_submit("long task", {})
  view.opts.on_interrupt()
  eq(last_sent().request.subtype, "interrupt", "interrupt")
  local count = #fake.sent
  view.opts.on_interrupt()
  eq(#fake.sent, count, "not twice")
  emit(proc, { type = "result", subtype = "error_during_execution", is_error = true })
  eq(items_of(view, "tool")[1].name, "Interrupted", "shown")
  eq(view.agent.state, "idle", "idle")
end)

test("changing the mode or model sends a request and reverts on error", function()
  local _, view, proc = open()
  view.opts.on_select("mode", "plan")
  eq(last_sent().request.subtype, "set_permission_mode", "mode request")
  eq(last_sent().request.mode, "plan", "mode")
  emit(proc, {
    type = "control_response",
    response = { subtype = "error", request_id = last_sent().request_id, error = "nope" },
  })
  eq(view.dropdowns[1].selected, "default", "reverted")

  view.opts.on_select("model", "sonnet")
  eq(last_sent().request.subtype, "set_model", "model request")
  eq(last_sent().request.model, "sonnet", "model")
  view.opts.on_select("model", "default")
  eq(last_sent().request.model, nil, "default is sent without a name")
end)

test("Open in TUI resumes the session in a terminal and closes the chat", function()
  local _, view, proc = open({ cwd = "/r" })
  view.opts.on_submit("hi", {})
  emit(proc, { type = "system", subtype = "init", session_id = "s42", model = "m" })
  view.opts.on_link(nil, "Open in TUI")
  local tui = fake.views[#fake.views]
  eq(tui.opts.kind, "terminal", "terminal")
  eq(table.concat(tui.opts.cmd, " "), "claude --resume s42", "resume")
  eq(tui.opts.cwd, "/r", "cwd")
  assert(view.closed, "chat closed")
  assert(proc.killed, "process stopped")
end)

test("the process exiting shows why and removes the agent", function()
  local _, view, proc = open()
  view.opts.on_submit("hi", {})
  emit(proc, {
    type = "control_request",
    request_id = "p5",
    request = { subtype = "can_use_tool", tool_name = "Bash", input = { command = "ls" } },
  })
  proc.opts.on_stderr("Error: not logged in")
  proc.opts.on_exit(1)
  eq(next(view.asks), nil, "cards removed")
  eq(view.working, nil, "working hidden")
  eq(view.agent, nil, "agent removed")
  local notice = items_of(view, "tool")[1]
  eq(notice.summary, "exited with code 1", "summary")
  eq(notice.output, "Error: not logged in", "stderr")
  view.opts.on_submit("again", {})
  eq(items_of(view, "tool")[2].name, "Not running", "submit after exit")
end)

test("closing the tab kills the process", function()
  local _, view, proc = open()
  view:close()
  assert(proc.killed, "killed")
  proc.opts.on_exit(nil)
end)

test("invalid JSON lines are ignored", function()
  local _, view, proc = open()
  proc.opts.on_stdout("not json")
  proc.opts.on_stdout("")
  eq(#view.order, 0, "no items")
end)

test("transcript helpers", function()
  local t = require("claude-code.transcript")
  eq(t.first_line("  hello\nworld"), "hello", "first line")
  eq(t.first_line("\n\n"), nil, "empty")
  eq(t.first_line(string.rep("あ", 5), 3), "あああ…", "utf-8 cut")
  eq(t.summary("Bash", { command = "cargo test\n--all" }), "cargo test", "bash")
  eq(t.summary("Grep", { pattern = "fn main", path = "/r/src" }, "/r"), "fn main in src", "grep")
  eq(t.summary("Mystery", { b = "two", a = "one" }), "one", "first string field")
  eq(
    t.result_text({ { type = "text", text = "a" }, { type = "image" } }),
    "a\n[image]",
    "result text"
  )
  eq(t.context({ input_tokens = 500 }, 1000), 0.5, "context")
  eq(t.context({ input_tokens = 5000 }, 1000), 1, "clamped")
  eq(t.context(nil, 1000), nil, "no usage")
end)

test("question helpers", function()
  local t = require("claude-code.transcript")
  eq(#t.questions({ questions = { { question = "A?" }, { header = "x" }, "junk" } }), 1, "valid")
  eq(#t.questions(nil), 0, "no input")

  local request, choices = t.question_card({
    question = "Pick\none",
    options = {
      { label = "  A  ", description = "  " },
      { description = "no label" },
      { label = "B", description = " about B " },
    },
  })
  eq(request.title, "Pick", "title is one line")
  eq(request.description, "Pick\none", "full question under the title")
  eq(t.question_card({ question = " Short? " }).description, nil, "no description when it fits")
  eq(labels_of({ request = request }), "A | B | Other | Skip", "options")
  eq(request.options[1].description, nil, "a blank description is left out")
  eq(request.options[2].description, "about B", "description trimmed")
  local odd = t.question_card({
    question = "Q",
    options = { { label = "N", description = 1 }, { label = "M", description = " a\nb " } },
  })
  eq(odd.options[1].description, nil, "a non-string description is left out")
  eq(odd.options[2].description, "a\nb", "inner newlines kept")
  eq(t.question_answer(choices, 1), "  A  ", "the label as Claude wrote it")
  eq(t.question_answer(choices, 3, "typed"), "typed", "other")
  eq(t.question_answer(choices, 3, nil), nil, "other without a message")
  eq(t.question_answer(choices, 4), false, "skip")

  local many = {}
  for i = 1, 12 do
    many[i] = { label = "o" .. i }
  end
  request = t.question_card({ question = "Q", options = many })
  eq(#request.options, 9, "at most 9 options")
  eq(request.options[8].label, "Other", "Other kept")
  eq(request.options[9].label, "Skip", "Skip kept")

  local input = { questions = { { question = "Q" } }, metadata = { source = "x" } }
  local answered = t.answered_input(input, { Q = "A" })
  eq(answered.questions, input.questions, "questions")
  eq(answered.answers.Q, "A", "answers")
  eq(answered.metadata, input.metadata, "other fields kept")
  eq(input.answers, nil, "input not changed")
end)

-- Runner -------------------------------------------------------------------------------------

local failed = 0
for _, t in ipairs(tests) do
  reset()
  local ok, err = pcall(t.fn)
  if ok then
    print("ok   " .. t.name)
  else
    failed = failed + 1
    print("FAIL " .. t.name .. "\n     " .. tostring(err))
  end
end
print(string.format("%d tests, %d failed", #tests, failed))
os.exit(failed == 0 and 0 or 1)
