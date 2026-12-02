-- One Claude Code session in a Kugutsu chat view: the `claude` process, the view, and what
-- connects them.
local protocol = require("claude-code.protocol")
local transcript = require("claude-code.transcript")

local Session = {}
Session.__index = Session

local AGENT_KIND = "Claude Code"
local STDERR_LINES = 20

-- `initialize` does not list the permission modes, so they are fixed here. Auto mode depends on
-- the model (`supportsAutoMode` in `initialize`) and is added by `Session:modes()`.
local MODES = {
  { value = "default", label = "Ask before edits" },
  { value = "acceptEdits", label = "Edit automatically" },
  { value = "plan", label = "Plan mode" },
}
local AUTO_MODE = { value = "auto", label = "Auto mode" }

local function home()
  return os.getenv("HOME")
end

-- `~/x` -> `/home/me/x`, so the path works for programs that do not expand `~`.
local function expand(path)
  if type(path) == "string" and path:sub(1, 1) == "~" and home() then
    return home() .. path:sub(2)
  end
  return path
end

-- Where the user is working: the active pane's directory (Kugutsu with `kugutsu.pane`), else
-- Kugutsu's own working directory.
local function default_cwd()
  local pane = kugutsu.pane
  return pane and pane.cwd and pane.cwd() or os.getenv("PWD")
end

-- `/home/me/x` -> `~/x`, for display.
local function shorten(path)
  local h = home()
  if type(path) == "string" and h and (path == h or path:sub(1, #h + 1) == h .. "/") then
    return "~" .. path:sub(#h + 1)
  end
  return path
end

local function lines_of(text)
  local lines = {}
  for line in (text or ""):gmatch("[^\r\n]+") do
    lines[#lines + 1] = line
  end
  return lines
end

-- Opens a chat view and starts Claude Code in it. `opts` are the merged options of
-- `require("claude-code")` (see init.lua).
function Session.open(opts)
  local self = setmetatable({
    opts = opts,
    cwd = expand(opts.cwd) or default_cwd(),
    mode = opts.permission_mode or "default",
    model = opts.model or "default",
    models = nil,
    -- model value -> whether it supports auto mode (`supportsAutoMode` in `initialize`)
    auto_mode = nil,
    -- tool_use_id -> { id = item id (tool rows only), path = absolute path (edits) }
    tools = {},
    -- item id -> absolute path, for "Open in editor"
    paths = {},
    -- control request id we sent -> { on_success, on_error }
    pending = {},
    next_request = 0,
    -- request_id of a can_use_tool request -> ids of its cards (one per question for
    -- AskUserQuestion)
    asks = {},
    stderr = {},
    busy = false,
    closed = false,
  }, Session)

  self.view = kugutsu.view.open({
    kind = "chat",
    title = opts.title,
    icon = "chat",
    on_close = function()
      self:on_close()
    end,
    on_submit = function(text, attachments)
      self:submit(text, attachments)
    end,
    on_interrupt = function()
      self:interrupt()
    end,
    on_link = function(id, label)
      self:link(id, label)
    end,
    on_select = function(id, value)
      self:select(id, value)
    end,
  })
  self:header()
  self:dropdowns()

  self.proc = kugutsu.process.spawn(protocol.args(opts), {
    cwd = self.cwd,
    on_stdout = function(line)
      self:on_line(line)
    end,
    on_stderr = function(line)
      self:on_stderr(line)
    end,
    on_exit = function(code)
      self:on_exit(code)
    end,
  })
  self:request({ subtype = "initialize" }, function(response)
    self:on_initialize(response)
  end)
  self:load_git()
  return self
end

-- Sending -------------------------------------------------------------------------------------

function Session:send(message)
  if self.proc then
    self.proc:write(kugutsu.json.encode(message) .. "\n")
  end
end

function Session:request(request, on_success, on_error)
  self.next_request = self.next_request + 1
  local id = "kugutsu-" .. self.next_request
  self.pending[id] = { on_success = on_success, on_error = on_error }
  self:send(protocol.request(id, request))
end

-- View state ----------------------------------------------------------------------------------

function Session:header()
  if self.closed then
    return
  end
  self.view:set_header({
    title = self.title or "New session",
    directory = shorten(self.cwd),
    branch = self.branch,
    context = self.context,
    links = { "Open in TUI" },
  })
end

local function with_selected(options, selected)
  for _, option in ipairs(options) do
    if option.value == selected then
      return options
    end
  end
  local copy = { { value = selected, label = selected } }
  for _, option in ipairs(options) do
    copy[#copy + 1] = option
  end
  return copy
end

-- The permission modes the selected model offers.
function Session:modes()
  if self.auto_mode and self.auto_mode[self.model] then
    local modes = { table.unpack(MODES) }
    modes[#modes + 1] = AUTO_MODE
    return modes
  end
  return MODES
end

function Session:dropdowns()
  if self.closed then
    return
  end
  local dropdowns = {
    {
      id = "mode",
      selected = self.mode,
      cycle_key = "shift-tab",
      options = with_selected(self:modes(), self.mode),
    },
  }
  if self.models and #self.models > 0 then
    dropdowns[#dropdowns + 1] = {
      id = "model",
      selected = self.model,
      key = "alt-p",
      options = with_selected(self.models, self.model),
    }
  end
  self.view:set_dropdowns(dropdowns)
end

function Session:update_agent()
  if self.closed then
    return
  end
  if self.exited then
    self.view:set_agent(nil)
  elseif next(self.asks) then
    self.view:set_agent({ kind = AGENT_KIND, state = "blocked" })
  elseif self.busy then
    self.view:set_agent({ kind = AGENT_KIND, state = "working" })
  else
    self.view:set_agent({ kind = AGENT_KIND, state = "idle" })
  end
end

function Session:working(label, detail)
  if self.closed then
    return
  end
  if label then
    self.view:set_working({ label = label, detail = detail })
  else
    self.view:set_working(nil)
  end
end

function Session:notice(name, summary, output)
  if self.closed then
    return
  end
  self.view:append({
    type = "tool",
    name = name,
    summary = summary,
    status = "error",
    output = output,
  })
end

-- Git: branch for the header and files for `@` -------------------------------------------------

function Session:load_git()
  if not self.cwd then
    return
  end
  kugutsu.system({ "git", "-C", self.cwd, "rev-parse", "--abbrev-ref", "HEAD" }, function(result)
    if result.code == 0 and not self.closed then
      self.branch = transcript.first_line(result.stdout)
      self:header()
    end
  end)
  kugutsu.system({ "git", "-C", self.cwd, "ls-files" }, function(result)
    if result.code ~= 0 or self.closed then
      return
    end
    local files = lines_of(result.stdout)
    local max = self.opts.max_files
    while #files > max do
      table.remove(files)
    end
    self.view:set_completions("@", files)
  end)
end

-- Messages from Claude Code -------------------------------------------------------------------

function Session:on_line(line)
  if line == "" then
    return
  end
  local ok, message = pcall(kugutsu.json.decode, line)
  if not ok or type(message) ~= "table" then
    return
  end
  self:handle(message)
end

function Session:handle(message)
  local kind = message.type
  if kind == "control_response" then
    self:on_control_response(message.response or {})
  elseif kind == "control_request" then
    self:on_control_request(message.request_id, message.request or {})
  elseif kind == "control_cancel_request" then
    self:on_cancel(message.request_id)
  elseif kind == "system" then
    self:on_system(message)
  elseif kind == "assistant" then
    self:on_assistant(message)
  elseif kind == "user" then
    self:on_user(message)
  elseif kind == "result" then
    self:on_result(message)
  end
end

function Session:on_control_response(response)
  local pending = self.pending[response.request_id]
  if not pending then
    return
  end
  self.pending[response.request_id] = nil
  if response.subtype == "success" then
    if pending.on_success then
      pending.on_success(type(response.response) == "table" and response.response or {})
    end
  elseif pending.on_error then
    pending.on_error(tostring(response.error))
  end
end

function Session:on_initialize(response)
  local commands = {}
  for _, command in ipairs(type(response.commands) == "table" and response.commands or {}) do
    local label = type(command) == "table" and transcript.first_line(command.name)
    if label then
      commands[#commands + 1] =
        { label = label, detail = transcript.first_line(command.description) }
    end
  end
  if #commands > 0 and not self.closed then
    self.view:set_completions("/", commands)
  end

  -- The options are passed to `set_dropdowns` as they are, so they hold only `value` and `label`.
  local models, auto_mode = {}, {}
  for _, model in ipairs(type(response.models) == "table" and response.models or {}) do
    if type(model) == "table" and transcript.first_line(model.value) then
      models[#models + 1] = {
        value = model.value,
        label = transcript.first_line(model.displayName) or model.value,
      }
      auto_mode[model.value] = model.supportsAutoMode == true
    end
  end
  self.models = models
  self.auto_mode = auto_mode
  if type(response.current_permission_mode) == "string" then
    self.mode = response.current_permission_mode
  end
  self:dropdowns()
end

function Session:on_system(message)
  if message.subtype == "init" then
    self.session_id = message.session_id
    self.model_name = message.model
  end
end

-- Subagents report their own messages with `parent_tool_use_id`; the view shows only the main
-- conversation, where a subagent is one tool row (Task).
local function from_subagent(message)
  return type(message.parent_tool_use_id) == "string"
end

function Session:on_assistant(message)
  if from_subagent(message) or self.closed then
    return
  end
  local body = message.message or {}
  if type(body.usage) == "table" then
    self.last_usage = body.usage
  end
  for _, block in ipairs(type(body.content) == "table" and body.content or {}) do
    if block.type == "text" and type(block.text) == "string" and block.text:match("%S") then
      self.view:append({ type = "assistant", text = block.text })
    elseif block.type == "tool_use" then
      self:on_tool_use(block)
    end
  end
end

function Session:on_tool_use(block)
  local input = type(block.input) == "table" and block.input or {}
  local tool = { path = type(input.file_path) == "string" and input.file_path or nil }
  for _, item in ipairs(transcript.tool_items(block.name, block.input, self.cwd)) do
    if item.type == "todo" and self.todo then
      -- One checklist per session, updated in place.
      self.view:update(self.todo, { items = item.items })
    else
      local id = self.view:append(item)
      if item.type == "todo" then
        self.todo = id
      elseif item.type == "tool" then
        tool.id = id
      elseif item.type == "diff" and tool.path then
        self.paths[id] = tool.path
      end
    end
  end
  self.tools[block.id] = tool
  self:working(block.name, transcript.summary(block.name, block.input, self.cwd))
end

function Session:on_user(message)
  if from_subagent(message) or self.closed then
    return
  end
  local content = (message.message or {}).content
  for _, block in ipairs(type(content) == "table" and content or {}) do
    if type(block) == "table" and block.type == "tool_result" then
      self:on_tool_result(block)
    end
  end
  if self.busy then
    self:working("Thinking")
  end
end

function Session:on_tool_result(block)
  local tool = self.tools[block.tool_use_id]
  if not tool then
    return
  end
  self.tools[block.tool_use_id] = nil
  local output = transcript.result_text(block.content)
  if tool.id then
    self.view:update(tool.id, {
      status = block.is_error == true and "error" or "done",
      output = output ~= "" and output or nil,
    })
  elseif block.is_error == true then
    -- A diff or a checklist has no status: show the failure as its own row.
    self:notice("Failed", transcript.first_line(output), output)
  end
end

function Session:on_result(message)
  self.busy = false
  self.interrupting = false
  local usage = type(message.modelUsage) == "table" and message.modelUsage or {}
  local model = usage[self.model_name or ""]
  if not model then
    for _, entry in pairs(usage) do
      model = entry
      break
    end
  end
  self.context = transcript.context(self.last_usage, model and model.contextWindow) or self.context
  if message.subtype == "error_during_execution" then
    self:notice("Interrupted")
  elseif message.subtype ~= "success" then
    self:notice("Stopped", message.subtype)
  elseif message.is_error == true then
    local text = type(message.result) == "string" and message.result or nil
    self:notice("Error", transcript.first_line(text), text)
  end
  self:working(nil)
  self:header()
  self:update_agent()
end

-- Permission requests and questions ---------------------------------------------------------------

function Session:on_control_request(id, request)
  if request.subtype ~= "can_use_tool" then
    self:send(protocol.error(id, "unsupported control request: " .. tostring(request.subtype)))
    return
  end
  if self.closed then
    self:send(protocol.deny(id, "The chat view was closed."))
    return
  end
  if request.tool_name == "AskUserQuestion" then
    self:on_question(id, request)
  else
    self:on_permission(id, request)
  end
end

function Session:on_permission(id, request)
  local name = type(request.tool_name) == "string" and request.tool_name or "tool"
  local options, actions = transcript.permission_options(request.permission_suggestions)
  local display = type(request.display_name) == "string" and request.display_name or name
  local cards = {}
  cards[1] = self.view:ask({
    title = "Allow " .. display .. "?",
    tool = name,
    input = transcript.permission_input(name, request.input, self.cwd),
    description = type(request.description) == "string" and request.description or nil,
    options = options,
  }, function(option, message)
    if self.asks[id] ~= cards then
      return
    end
    self.asks[id] = nil
    local action = actions[option] or actions[#actions]
    if action.behavior == "allow" then
      self:send(protocol.allow(id, request.input, action.permissions))
      if action.mode then
        self.mode = action.mode
        self:dropdowns()
      end
    else
      self:send(protocol.deny(id, message or "The user denied this tool use."))
    end
    self:update_agent()
  end)
  self.asks[id] = cards
  self:update_agent()
end

-- AskUserQuestion: one card per question, queued in order. Claude gets the answers once every
-- question is answered; Skip on any card declines them all. Other without a message asks the
-- question again, at the end of the queue.
function Session:on_question(id, request)
  local questions = transcript.questions(request.input)
  if #questions == 0 then
    self:send(protocol.deny(id, "No questions to answer."))
    return
  end
  local cards, answers, left = {}, {}, #questions

  local function finish()
    self.asks[id] = nil
    self:update_agent()
  end

  local function show(question)
    local card, choices = transcript.question_card(question)
    cards[#cards + 1] = self.view:ask(card, function(option, message)
      if self.asks[id] ~= cards then
        return
      end
      local answer = transcript.question_answer(choices, option, message)
      if answer == false then
        self:cancel_cards(cards)
        self:send(protocol.deny(id, "The user declined to answer the questions."))
        finish()
      elseif answer == nil then
        -- Other without a message: ask again.
        show(question)
      else
        answers[question.question] = answer
        left = left - 1
        if left == 0 then
          self:send(protocol.allow(id, transcript.answered_input(request.input, answers)))
          finish()
        end
      end
    end)
  end

  for _, question in ipairs(questions) do
    show(question)
  end
  self.asks[id] = cards
  self:update_agent()
end

-- Removes the cards of a request; an answered one is ignored by the view. After the view is
-- closed its cards are gone already.
function Session:cancel_cards(cards)
  if self.closed then
    return
  end
  for _, card in ipairs(cards) do
    self.view:cancel_ask(card)
  end
end

function Session:on_cancel(id)
  local cards = self.asks[id]
  if not cards then
    return
  end
  self.asks[id] = nil
  self:cancel_cards(cards)
  self:update_agent()
end

-- User actions --------------------------------------------------------------------------------

function Session:submit(text, attachments)
  if self.exited then
    self:notice("Not running", "Claude Code has exited; open a new tab")
    return
  end
  local labels, mentions = {}, {}
  for _, attachment in ipairs(attachments or {}) do
    labels[#labels + 1] = attachment.label
    mentions[#mentions + 1] = "@" .. attachment.value
  end
  self.view:append({ type = "user", text = text, attachments = #labels > 0 and labels or nil })
  if not self.title then
    self.title = transcript.first_line(text, 60)
    if self.title then
      self:header()
    end
  end
  local body = text
  if #mentions > 0 then
    body = table.concat(mentions, " ") .. "\n" .. text
  end
  self:send(protocol.user(body))
  self.busy = true
  self:working("Thinking")
  self:update_agent()
end

function Session:interrupt()
  if not self.busy or self.interrupting then
    return
  end
  self.interrupting = true
  self:request({ subtype = "interrupt" }, nil, function(err)
    self.interrupting = false
    self:notice("Could not interrupt", transcript.first_line(err), err)
  end)
end

function Session:select(id, value)
  if id == "mode" then
    local old = self.mode
    self.mode = value
    self:request({ subtype = "set_permission_mode", mode = value }, nil, function(err)
      self.mode = old
      self:dropdowns()
      self:notice("Could not change the mode", transcript.first_line(err), err)
    end)
  elseif id == "model" then
    local old = self.model
    self.model = value
    -- Auto mode depends on the model.
    self:dropdowns()
    -- "default" means the model Claude Code picks: sent without a name.
    local request = { subtype = "set_model" }
    if value ~= "default" then
      request.model = value
    end
    self:request(request, nil, function(err)
      self.model = old
      self:dropdowns()
      self:notice("Could not change the model", transcript.first_line(err), err)
    end)
  end
end

function Session:link(id, label)
  if id == nil and label == "Open in TUI" then
    self:open_in_tui()
  elseif label == "Open in editor" and self.paths[id] then
    local cmd = {}
    for _, arg in ipairs(self.opts.editor) do
      cmd[#cmd + 1] = arg
    end
    cmd[#cmd + 1] = self.paths[id]
    kugutsu.view.open({ kind = "terminal", cmd = cmd, cwd = self.cwd })
  end
end

-- Hands the session to Claude Code's own terminal UI: the GUI process stops first, so the two
-- never write to the same session.
function Session:open_in_tui()
  local cmd = {}
  for _, arg in ipairs(self.opts.cmd) do
    cmd[#cmd + 1] = arg
  end
  if self.session_id then
    cmd[#cmd + 1] = "--resume"
    cmd[#cmd + 1] = self.session_id
  end
  kugutsu.view.open({ kind = "terminal", cmd = cmd, cwd = self.cwd, title = self.opts.title })
  self.view:close()
end

-- Process and view lifecycle ------------------------------------------------------------------

function Session:on_stderr(line)
  self.stderr[#self.stderr + 1] = line
  if #self.stderr > STDERR_LINES then
    table.remove(self.stderr, 1)
  end
end

function Session:on_exit(code)
  self.proc = nil
  self.exited = true
  self.busy = false
  if self.closed then
    return
  end
  for id, cards in pairs(self.asks) do
    self:cancel_cards(cards)
    self.asks[id] = nil
  end
  self:working(nil)
  local summary = code == nil and "killed or could not start" or ("exited with code " .. code)
  local output = #self.stderr > 0 and table.concat(self.stderr, "\n") or nil
  self:notice("Claude Code stopped", summary, output)
  self:update_agent()
end

function Session:on_close()
  self.closed = true
  if self.proc then
    self.proc:kill()
  end
end

return Session
