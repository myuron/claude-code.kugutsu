-- Messages exchanged with `claude -p --input-format stream-json --output-format stream-json`.
--
-- With `--permission-prompt-tool stdio`, Claude Code asks the host (this plugin) before using a
-- tool, and accepts control requests (initialize, interrupt, set_permission_mode, set_model).
-- These control messages are what the Agent SDK uses; they are not documented by Claude Code.
local M = {}

local FLAGS = {
  "-p",
  "--verbose",
  "--input-format",
  "stream-json",
  "--output-format",
  "stream-json",
  "--permission-prompt-tool",
  "stdio",
}

-- The argv that starts Claude Code for a chat view.
-- `opts.cmd` is the program (a list, e.g. { "claude" }), `opts.args` extra arguments.
function M.args(opts)
  local argv = {}
  local function add(...)
    for _, arg in ipairs({ ... }) do
      argv[#argv + 1] = arg
    end
  end
  for _, arg in ipairs(opts.cmd) do
    add(arg)
  end
  add(table.unpack(FLAGS))
  if opts.model then
    add("--model", opts.model)
  end
  if opts.permission_mode then
    add("--permission-mode", opts.permission_mode)
  end
  if opts.resume then
    add("--resume", opts.resume)
  elseif opts.continue then
    add("--continue")
  end
  for _, arg in ipairs(opts.args or {}) do
    add(arg)
  end
  return argv
end

function M.user(text)
  return { type = "user", message = { role = "user", content = text } }
end

function M.request(id, request)
  return { type = "control_request", request_id = id, request = request }
end

local function response(id, body)
  return {
    type = "control_response",
    response = { subtype = "success", request_id = id, response = body },
  }
end

-- Answer to `can_use_tool`: run the tool with `input`. `permissions` (optional) is a list of
-- `permission_suggestions` from the request to apply, e.g. "always allow" rules.
function M.allow(id, input, permissions)
  return response(
    id,
    { behavior = "allow", updatedInput = input, updatedPermissions = permissions }
  )
end

-- Answer to `can_use_tool`: do not run the tool. Claude reads `message` and goes on.
function M.deny(id, message)
  return response(id, { behavior = "deny", message = message })
end

-- Answer to a control request this plugin does not handle, so Claude Code does not wait for it.
function M.error(id, message)
  return {
    type = "control_response",
    response = { subtype = "error", request_id = id, error = message },
  }
end

return M
