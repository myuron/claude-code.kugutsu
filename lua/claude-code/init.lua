-- claude-code.kugutsu: Claude Code in a Kugutsu chat view.
local Session = require("claude-code.session")

local M = {}

local DEFAULTS = {
  -- The program that runs Claude Code, as a list (e.g. { "bunx", "@anthropic-ai/claude-code" }).
  cmd = { "claude" },
  -- Extra arguments for every session.
  args = {},
  -- Model and permission mode a session starts with (nil: Claude Code's defaults).
  model = nil,
  permission_mode = nil,
  -- Working directory of new sessions (nil: the active pane's, else Kugutsu's working directory).
  cwd = nil,
  -- Tab title.
  title = "Claude Code",
  -- The editor "Open in editor" runs in a terminal tab, with the file path appended.
  editor = nil,
  -- At most this many files from `git ls-files` are offered for `@`.
  max_files = 5000,
}

local TYPES = {
  cmd = "list",
  args = "list",
  model = "string",
  permission_mode = "string",
  cwd = "string",
  title = "string",
  editor = "list",
  max_files = "integer",
}

local function is_list(value)
  if type(value) ~= "table" then
    return false
  end
  for key, item in pairs(value) do
    if math.type(key) ~= "integer" or key < 1 or key > #value or type(item) ~= "string" then
      return false
    end
  end
  return true
end

local function check(opts, where)
  if opts == nil then
    return {}
  end
  if type(opts) ~= "table" then
    error(where .. ": options must be a table", 3)
  end
  for key, value in pairs(opts) do
    local expected = TYPES[key]
    if not expected then
      error(string.format("%s: unknown option '%s'", where, tostring(key)), 3)
    end
    local ok
    if expected == "list" then
      ok = is_list(value)
    elseif expected == "integer" then
      ok = math.type(value) == "integer" and value > 0
    else
      ok = type(value) == expected
    end
    if not ok then
      error(string.format("%s: '%s' must be a %s", where, key, expected), 3)
    end
  end
  if opts.cmd and #opts.cmd == 0 then
    error(where .. ": 'cmd' must not be empty", 3)
  end
  return opts
end

local function merge(base, extra)
  local merged = {}
  for key, value in pairs(base) do
    merged[key] = value
  end
  for key, value in pairs(extra) do
    merged[key] = value
  end
  return merged
end

local options = merge(DEFAULTS, {})

function M.setup(opts)
  options = merge(DEFAULTS, check(opts, "claude-code.setup"))
end

local function session_options(opts, extra)
  local merged = merge(options, check(opts, "claude-code"))
  for key, value in pairs(extra) do
    merged[key] = value
  end
  if not merged.editor then
    merged.editor = { os.getenv("VISUAL") or os.getenv("EDITOR") or "vi" }
  end
  return merged
end

-- Opens a new Claude Code session in a chat tab. `opts` overrides the options of `setup`.
function M.new_tab(opts)
  return Session.open(session_options(opts, {}))
end

-- Continues the most recent session of the working directory (`claude --continue`).
-- The earlier messages are not shown again; the conversation goes on from there.
function M.continue(opts)
  return Session.open(session_options(opts, { continue = true }))
end

-- Resumes the session with the given id (`claude --resume <id>`).
function M.resume(session_id, opts)
  if type(session_id) ~= "string" or session_id == "" then
    error("claude-code.resume: session id must be a non-empty string", 2)
  end
  return Session.open(session_options(opts, { resume = session_id }))
end

return M
