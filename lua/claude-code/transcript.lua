-- Turns Claude Code's messages into items of a Kugutsu chat view (README "Chat views").
-- Pure functions: no `kugutsu` calls, so they can be tested alone.
local M = {}

-- The first line of `text`, trimmed and cut to `max` characters (UTF-8 aware).
function M.first_line(text, max)
  if type(text) ~= "string" then
    return nil
  end
  local line = text:match("^%s*([^\r\n]*)") or ""
  line = line:gsub("%s+$", "")
  max = max or 80
  if utf8.len(line) and utf8.len(line) > max then
    line = line:sub(1, utf8.offset(line, max + 1) - 1) .. "…"
  end
  if line == "" then
    return nil
  end
  return line
end

-- `path` relative to `cwd` when it is inside it.
function M.relative(path, cwd)
  if type(path) ~= "string" then
    return nil
  end
  if cwd and path:sub(1, #cwd + 1) == cwd .. "/" then
    return path:sub(#cwd + 2)
  end
  return path
end

local function string_field(input, key)
  local value = input[key]
  if type(value) == "string" then
    return value
  end
end

-- One line that says what a tool call does, e.g. `src/main.rs` for Read.
function M.summary(name, input, cwd)
  if type(input) ~= "table" then
    return nil
  end
  local path = string_field(input, "file_path") or string_field(input, "notebook_path")
  if path then
    return M.first_line(M.relative(path, cwd))
  end
  if name == "Bash" then
    return M.first_line(string_field(input, "command"))
  end
  if name == "Grep" then
    local pattern = string_field(input, "pattern")
    local where = string_field(input, "path")
    if pattern and where then
      return M.first_line(pattern .. " in " .. M.relative(where, cwd))
    end
    return M.first_line(pattern)
  end
  for _, key in ipairs({ "pattern", "url", "query", "description", "prompt", "skill" }) do
    local value = string_field(input, key)
    if value then
      return M.first_line(value)
    end
  end
  -- Anything else: the first string field, in key order so it is stable.
  local keys = {}
  for key, value in pairs(input) do
    if type(key) == "string" and type(value) == "string" then
      keys[#keys + 1] = key
    end
  end
  table.sort(keys)
  if keys[1] then
    return M.first_line(input[keys[1]])
  end
end

local TODO_STATUS = { pending = "pending", in_progress = "in_progress", completed = "done" }

function M.todo_items(todos)
  local items = {}
  for _, todo in ipairs(type(todos) == "table" and todos or {}) do
    local text = todo.status == "in_progress" and todo.activeForm or todo.content
    text = M.first_line(text, 200) or M.first_line(todo.content, 200)
    if text then
      items[#items + 1] = { text = text, status = TODO_STATUS[todo.status] or "pending" }
    end
  end
  return items
end

-- The items a tool call is shown as. Edits become diffs, TodoWrite a checklist, anything else a
-- collapsed tool row. Each item comes with `kind` so the caller knows how to finish it.
function M.tool_items(name, input, cwd)
  input = type(input) == "table" and input or {}
  local path = string_field(input, "file_path")
  if name == "Edit" and path then
    return {
      {
        type = "diff",
        path = M.relative(path, cwd),
        old = string_field(input, "old_string") or "",
        new = string_field(input, "new_string") or "",
        links = { "Open in editor" },
      },
    }
  end
  if name == "MultiEdit" and path and type(input.edits) == "table" then
    local items = {}
    for _, edit in ipairs(input.edits) do
      items[#items + 1] = {
        type = "diff",
        path = M.relative(path, cwd),
        old = string_field(edit, "old_string") or "",
        new = string_field(edit, "new_string") or "",
        links = { "Open in editor" },
      }
    end
    if #items > 0 then
      return items
    end
  end
  if name == "Write" and path then
    return {
      {
        type = "diff",
        path = M.relative(path, cwd),
        old = "",
        new = string_field(input, "content") or "",
        links = { "Open in editor" },
      },
    }
  end
  if name == "TodoWrite" then
    local todos = M.todo_items(input.todos)
    if #todos > 0 then
      return { { type = "todo", items = todos } }
    end
    return {}
  end
  return { { type = "tool", name = name, summary = M.summary(name, input, cwd) } }
end

-- The text of a tool result, which is a string or a list of content blocks.
function M.result_text(content)
  if type(content) == "string" then
    return content
  end
  if type(content) ~= "table" then
    return ""
  end
  local parts = {}
  for _, block in ipairs(content) do
    if type(block) == "table" then
      if block.type == "text" and type(block.text) == "string" then
        parts[#parts + 1] = block.text
      elseif block.type == "image" then
        parts[#parts + 1] = "[image]"
      end
    end
  end
  return table.concat(parts, "\n")
end

-- Context usage from 0 to 1: the prompt size of the last turn over the model's context window.
function M.context(usage, window)
  if type(usage) ~= "table" or type(window) ~= "number" or window <= 0 then
    return nil
  end
  local used = 0
  for _, key in ipairs({ "input_tokens", "cache_read_input_tokens", "cache_creation_input_tokens" }) do
    if type(usage[key]) == "number" then
      used = used + usage[key]
    end
  end
  return math.min(1, math.max(0, used / window))
end

local DESTINATION = {
  session = "for this session",
  localSettings = "in this project",
  projectSettings = "in this project (shared)",
  userSettings = "everywhere",
}

local MODE = {
  acceptEdits = "Allow and accept edits for this session",
  plan = "Allow and switch to plan mode",
  bypassPermissions = "Allow and skip permission checks",
}

local function rule_text(rule)
  if type(rule.ruleContent) == "string" then
    return string.format("%s(%s)", rule.toolName, rule.ruleContent)
  end
  return rule.toolName
end

-- The label of a permission suggestion, or nil for one this plugin does not offer.
function M.suggestion_label(suggestion)
  if type(suggestion) ~= "table" then
    return nil
  end
  local where = DESTINATION[suggestion.destination] or "for this session"
  if suggestion.type == "addRules" and suggestion.behavior == "allow" then
    local rules = {}
    for _, rule in ipairs(type(suggestion.rules) == "table" and suggestion.rules or {}) do
      if type(rule) == "table" and type(rule.toolName) == "string" then
        rules[#rules + 1] = rule_text(rule)
      end
    end
    if #rules > 0 then
      return M.first_line("Always allow " .. table.concat(rules, ", ") .. " " .. where, 120)
    end
  elseif suggestion.type == "addDirectories" and type(suggestion.directories) == "table" then
    local dirs = {}
    for _, dir in ipairs(suggestion.directories) do
      if type(dir) == "string" then
        dirs[#dirs + 1] = dir
      end
    end
    if #dirs > 0 then
      return M.first_line("Allow access to " .. table.concat(dirs, ", ") .. " " .. where, 120)
    end
  elseif suggestion.type == "setMode" then
    return MODE[suggestion.mode]
  end
end

-- Options of a permission request card and what each one does:
-- `{ behavior = "allow" | "deny", permissions = {...}?, mode = "..."? }`.
function M.permission_options(suggestions)
  local options = { { label = "Allow" } }
  local actions = { { behavior = "allow" } }
  for _, suggestion in ipairs(type(suggestions) == "table" and suggestions or {}) do
    local label = M.suggestion_label(suggestion)
    -- Leave room for Deny: a card has at most 9 options.
    if label and #options < 8 then
      options[#options + 1] = { label = label }
      actions[#actions + 1] = {
        behavior = "allow",
        permissions = { suggestion },
        mode = suggestion.type == "setMode" and suggestion.mode or nil,
      }
    end
  end
  options[#options + 1] = { label = "Deny and tell Claude what to do", message = true }
  actions[#actions + 1] = { behavior = "deny" }
  return options, actions
end

-- What a permission request card shows as code: the command for Bash, the path for file tools.
function M.permission_input(name, input, cwd)
  if type(input) ~= "table" then
    return nil
  end
  if name == "Bash" and type(input.command) == "string" then
    return input.command
  end
  local path = string_field(input, "file_path") or string_field(input, "notebook_path")
  if path then
    return M.relative(path, cwd)
  end
  return M.summary(name, input, cwd)
end

-- AskUserQuestion -----------------------------------------------------------------------------
-- Claude Code asks with `input.questions` (each `question`, `header`, `options[].label`,
-- `multiSelect`) and reads the answers from `updatedInput.answers`: question text -> label, or
-- the text the user typed. This is the Agent SDK's format; Claude Code does not document it.

-- The questions of an AskUserQuestion input that can be shown.
function M.questions(input)
  local questions = {}
  local list = type(input) == "table" and input.questions
  for _, question in ipairs(type(list) == "table" and list or {}) do
    if type(question) == "table" and M.first_line(question.question) then
      questions[#questions + 1] = question
    end
  end
  return questions
end

-- Leave room for Other and Skip: a card has at most 9 options.
local MAX_CHOICES = 7

-- The `view:ask` request of one question, and what each option answers (see `question_answer`).
function M.question_card(question)
  local options, choices = {}, {}
  local list = type(question.options) == "table" and question.options or {}
  for _, option in ipairs(list) do
    local label = type(option) == "table" and M.first_line(option.label)
    if label and #options < MAX_CHOICES then
      local description = type(option.description) == "string"
        and option.description:match("^%s*(.-)%s*$")
      options[#options + 1] = {
        label = label,
        description = description ~= "" and description or nil,
      }
      choices[#choices + 1] = { answer = option.label }
    end
  end
  -- Other and Skip always have a description, so Kugutsu stacks the options.
  options[#options + 1] = { label = "Other", description = "Type your own answer", message = true }
  choices[#choices + 1] = { other = true }
  options[#options + 1] = { label = "Skip", description = "Do not answer these questions" }
  choices[#choices + 1] = { skip = true }
  local title = M.first_line(question.question, 200)
  -- A question cut to one line is shown in full under the title.
  local full = question.question:match("^%s*(.-)%s*$")
  return { title = title, description = full ~= title and full or nil, options = options }, choices
end

-- The answer for the picked option: the label as Claude wrote it, the typed text for Other (nil
-- when there is none), or false for Skip.
function M.question_answer(choices, option, message)
  local choice = choices[option] or choices[#choices]
  if choice.skip then
    return false
  elseif choice.other then
    return message
  end
  return choice.answer
end

-- The input AskUserQuestion runs with once every question is answered.
function M.answered_input(input, answers)
  local answered = {}
  for key, value in pairs(input) do
    answered[key] = value
  end
  answered.answers = answers
  return answered
end

return M
