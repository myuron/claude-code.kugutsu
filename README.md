# claude-code.kugutsu

Use [Claude Code](https://claude.com/claude-code) in a chat tab of [Kugutsu](https://github.com/myuron/kugutsu), next to your terminals, like the Claude Code extension for VS Code.

- The conversation, with tool calls as collapsed rows, edits as diffs and the todo list as a checklist
- Permission requests as cards: allow, always allow (the suggestions Claude Code offers), or deny and tell Claude what to do instead. Number keys pick an option
- Questions from Claude (`AskUserQuestion`) as cards, one per question with the options and their descriptions stacked: pick one, type your own answer with **Other**, or **Skip** to decline
- A multi-line input with `/` commands and `@` files (from `git ls-files`) as chips
- The permission mode (`Shift-Tab` cycles) and the model (`Alt-p`) as dropdowns, switched without restarting
- Esc or the stop button interrupts
- The session shows in Kugutsu's agent sidebar as working, blocked, done or idle
- **Open in TUI** hands the session to Claude Code's own terminal UI (`claude --resume`), and **Open in editor** opens an edited file

## Requirements

- Kugutsu with `kugutsu.view` chat views and `kugutsu.process` (myuron/kugutsu#74)
- Claude Code on `PATH` (tested with 2.1.332), or another command that runs it (see `cmd` below)

The plugin runs `claude -p --input-format stream-json --output-format stream-json --permission-prompt-tool stdio` and talks to it with the control messages the Agent SDK uses. They are not documented by Claude Code and may change between releases.

## Usage

Add the plugin to `~/.config/kugutsu/init.lua` and map keys to open tabs (the plugin maps none):

```lua
kugutsu.plugins.setup({ "myuron/claude-code.kugutsu" })

kugutsu.keymap.set("<prefix>a", function()
  require("claude-code").new_tab()
end, { desc = "New Claude Code tab" })

kugutsu.keymap.set("<prefix>A", function()
  require("claude-code").continue()
end, { desc = "Continue the last Claude Code session" })
```

Then resolve and clone it with `kugutsu lock` and `kugutsu install`, and reload the configuration with `Ctrl-b` `r`.

| Function | Opens |
| --- | --- |
| `new_tab(opts)` | A new session |
| `continue(opts)` | The most recent session of the working directory (`claude --continue`) |
| `resume(session_id, opts)` | The session with that id (`claude --resume`) |

`opts` overrides the options of `setup` for that tab, e.g. `new_tab({ cwd = "~/src/kugutsu" })`.

## Options

```lua
kugutsu.plugins.setup({
  { "myuron/claude-code.kugutsu", opts = {
    cmd = { "claude" },        -- the program that runs Claude Code
    args = {},                 -- extra arguments for every session
    model = nil,               -- e.g. "sonnet"; nil: Claude Code's default
    permission_mode = nil,     -- e.g. "acceptEdits"; nil: Claude Code's default
    cwd = nil,                 -- working directory; nil: the active pane's
    title = "Claude Code",     -- tab title
    editor = nil,              -- e.g. { "nvim" }; nil: $VISUAL, $EDITOR or vi
    max_files = 5000,          -- files offered for @
  } },
})
```

Unknown options and options of the wrong type are errors.

Without `cwd`, a session starts in the directory of the active pane (`kugutsu.pane.cwd()`). When that is unknown (e.g. the active pane is a chat view), it starts in Kugutsu's working directory.

## Limitations

- `continue` and `resume` do not show the earlier messages; the conversation goes on from there.
- `Ctrl-b` `r` (`reload_config`) stops the running sessions: Kugutsu kills the processes and detaches the chat tabs, which keep their messages but no longer work. Open the session again with `continue`.
- Messages of subagents are not shown; a subagent is one tool row.
- Assistant text is shown when a message is complete, not token by token.

## Development

```sh
nix develop          # or direnv
lua tests/run.lua    # tests with a fake kugutsu
nix fmt              # stylua and nixfmt
nix flake check
```

Inside the devShell, `KUGUTSU_CONFIG` points to `init.lua` in the repository (ignored by Git), which loads the plugin from the working tree with `Ctrl-b` `a` and `Ctrl-b` `A`.
