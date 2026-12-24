# Quill

A native macOS markdown editor for long-form writing. It opens and saves plain `.md` files in place, speaks vim motions through a from-scratch engine, and keeps YAML frontmatter and `[[wikilinks]]` untouched.

There is no WKWebView, Electron, or JavaScript. The editor is AppKit on **TextKit 2 / `NSTextView`**. SwiftUI presents the picker and the sheets.

## Layout

| Module | What it is |
|---|---|
| **QuillVim** | Vim engine. No AppKit. `swift test` on Linux. |
| **QuillLSP** | Generic JSON-RPC LSP client (stdio). No AppKit. |
| **QuillFS** | Oil-style directory buffer → filesystem operations. |
| **QuillSearch** | Fuzzy matcher, grep (ripgrep optional), Telescope-style picker state. |
| **Quill** | macOS app (SwiftPM executable, macOS 14+ / Swift 6). |

## Build and test (Linux or macOS)

The engine, LSP client, directory planner, and picker all run here:

```bash
swift test
```

That is the verified suite on Linux.

## Build the app (macOS 14+, Swift 6.2)

Xcode 16.4 (Swift 6.1) does not compile the app. CI uses Xcode 26.3 (Swift 6.2) on macos-26, with complete concurrency checking. Linux `swift test` does not build this target.

```bash
swift build -c release --product Quill -Xswiftc -strict-concurrency=complete
./Scripts/bundle-app.sh          # → dist/Quill.app
./Scripts/install.sh             # copies the app to /Applications and `quill` to /usr/local/bin
swift test --filter QuillAppTests -Xswiftc -strict-concurrency=complete
Scripts/verify-quill            # QuillAppTests, then the QUILL_SMOKE launch check
```

Or open `Package.swift` in Xcode and run the **Quill** target. The app is not sandboxed, so it can open any folder and spawn configured language servers.

`QuillAppTests` (macOS) drives the editor through `keyDown`. `Scripts/verify-quill` runs those tests, then a short launch smoke (`quill smoke passed`). A green Linux test run is not a substitute. The recipe lives in `.cursor/skills/verify-quill/`.

## CLI

```bash
quill                    # empty window
quill path/to/note.md    # open a file
quill path/to/note.md:12 # cursor on line 12 (1-based)
quill note.md:12:3       # line 12, column 3 (1-based UTF-16)
quill +12 path/to/note.md
quill .                  # open this folder as a directory buffer
quill some/dir           # same, for that directory
```

The `quill` command resolves `/Applications/Quill.app` (or a local `dist/Quill.app`). If Quill is already running, it hands the path to that instance over a per-user Unix socket and brings the window forward. Otherwise it launches with `open -a` and returns when `open` does. A line or column is `quill://open?path&line&column`. If that file is already the open buffer, Quill moves the cursor and leaves unsaved edits in place. After `Scripts/install.sh`, `quill` is `/usr/local/bin/quill`.

## Writing feel

- Sans-serif body: the system font at 16pt (`fontSize` 10–32, `font` a family name; blank or missing uses the system font). Headings are system at 1.68 / 1.38 / 1.18 / 1.08 / 1.0 / 1.0, medium on H1 and H4–H6, semibold on H2/H3, with `#` markers in the body size. Code and frontmatter are SF Mono, optically a touch smaller than the body. Line height is 1.45. A hard line break sits exactly one wrapped row below the line above; the blank line between paragraphs carries the paragraph gap. Headings keep extra space around the block, list items sit a little further apart than wrapped lines inside one item, and a fenced code block sits on one rounded wash
- Centered ~70-character column (`columnWidth`), with at least 128pt between the text and the window edge
- Live markdown styling in the buffer (headings, emphasis, strikethrough, inline code, lists, checkboxes, blockquotes, thematic breaks, GFM tables, `[links](url)`, `[[wikilinks]]`, dimmed syntax) without rewriting the file. List items sit in a gutter with a heavier accent marker, hanging wraps, and more space between items than wrapped lines inside one item; completed tasks recede. Tables use a monospaced face, a quiet alignment rule, and an emphasized header, on one rounded wash like a code block. Wide rows wrap within the column, and a table too wide to line up is shown as typed. `:TableFormat` pads cells so the pipes line up
- `![alt](path)` draws a preview under that line, fitted to the column. The source stays editable text: paths are relative to the file, absolute, or `~`, and `http`/`https` loads in the background. Set `images = false` to turn it off, or toggle it from the command palette
- Light is warm ivory paper and walnut ink; dark is obsidian with cream letters. One copper/bronze accent carries the caret, links, lists, and the active mode
- An empty untitled window (and an empty named file) shows its name and four keys to start from. Press `i` to write. `-`, find-file, and grep use the last folder you opened, or home — never `/`, and never the process cwd
- Focus mode: **⌃⌘F** (hides the status bar, larger margins)
- `[[` completion from filenames in the opened folder

Frontmatter and wikilinks are never rewritten. Saves write the buffer bytes (UTF-8, original LF vs CRLF preserved).

## Vim (QuillVim)

Own engine: parse **count → operator → motion or text object**. Motions return ranges; operators act on ranges. Every change is a replayable command for `.` and grouped undo.

**Modes:** normal, insert, visual, visual-line.

**Motions:** `h j k l` (`j`/`k` follow screen rows and keep the screen column; `gj`/`gk` do the same), `+ -` and `_` (buffer lines), Space and Backspace (cross line ends), `w b e W B E ge gE`, `0 ^ $` (`0`/`$` are the screen row; `g0`/`g$` are the buffer line), `g_`, `gg G`, `%`, `f t F T ; ,`, `{ }`, `( )`, `/ ? n N`.

**Operators:** `d c y > <` and `gu gU g~` with counts and any motion. `cw` behaves like `ce`. Inclusive/exclusive and linewise/charwise are implemented, including the rules that keep `dw` on its line and turn `d}` linewise when it covers whole lines. Behavior at line breaks is checked against Neovim.

**Text objects:** `iw aw`, `is as`, `ip ap`, quotes `i"/a"` `i'/a'` `` i`/a` ``, brackets `i(/a(` `ib`, `i[/a[`, `i{/a{` `iB`, `i</a<`.

**Commands:** `x X r s S o O A I a i p P u Ctrl-r J gJ ~ dd cc yy D C Y .` In visual mode: `d x c s y p r J u U ~ > < o`. In insert mode, Ctrl-w and Ctrl-u delete the word or the line before the caret.

**Lists:** in insert mode, Enter after a list or quote marker starts the next item (`- `, `2. `, `- [ ] `, `> `), and Enter on an empty item ends the list. `o` and `O` continue the list too. Elsewhere Enter, `o`, and `O` keep the line's indentation.

**Caret:** the block is the width of the glyph under it and the height of the tallest font on its screen row, so it does not resize as it crosses `#` markers, bold, or inline code.

**Registers:** unnamed, plus `"+` / `"*` for the system clipboard.

**Ex:** `:w` `:write` `:q` `:quit` `:wq` `:x` `:e` `:edit`. `:q` refuses a dirty buffer (`:q!` closes it). `:e` reloads the current file from disk (`:e!` reloads even when the buffer is dirty); `:e path` opens that path. Closing the window, or opening another file, while the buffer is dirty asks first: Return saves, ⌘D discards, and Escape cancels. `:theme` toggles light and dark; `:theme light`, `:theme dark`, and `:theme system` set it. The last runtime choice is remembered in `~/.config/quill/state.toml` and overrides `theme` in `config.toml` on the next launch. `:TableFormat` pads the GFM table under the cursor (`:%TableFormat` and `:3,5TableFormat` take a range). `:Comments` lists every CriticMarkup comment in the buffer. `:s` substitutes. `:set shiftwidth` is the only `:set` option.

**Comments:** CriticMarkup, stored in the file. `{>>note<<}` is a standalone comment. `{==passage==}{>>note<<}` anchors a note to a highlight. Both stay on one line. Markers recede like other markdown syntax, the note has a light accent wash, and the passage has a soft underline. Visual `<leader>c` wraps the selection and inserts inside the note; normal `<leader>c` inserts `{>><<}`. `<leader>cr` removes the note and unwraps the highlight as one undo. `]c` / `[c` jump. A lone `<leader>c` waits for `<leader>cr` or `<leader>ca`, then fires.

**Other:** `gd` (definition / wikilink), `K` (diagnostic or hover, on the status line), `gr` (references), `-` (parent directory), Enter (open a directory entry; in a file, move down), **leader** (Space by default). Those keys, the leader maps, and the ex names above are one command table: the palette label is the binding that runs.

**Wikilink completion:** in insert mode, `[[` opens a list. `Ctrl-n` / `Down` and `Ctrl-p` / `Up` move the highlight, `Ctrl-y` or `Tab` accepts it, `Ctrl-e` dismisses it, and `Esc` dismisses it and leaves insert mode.

`j`/`k` in normal and visual mode move by screen row and keep the horizontal position, including across a short row. `gj`/`gk` move by buffer line. `0`/`$` are the screen row; `g0`/`g$` are the buffer line. Operators stay on buffer lines (`dj`). `d$` deletes to the end of the screen row.

## Directory buffers (oil-style)

`-` in normal mode opens the current file's parent as an editable listing. Directories have a trailing `/`. `quill .` and `quill some/dir` start here.

| Key | Action |
|---|---|
| motions | normal vim |
| Enter | open file or descend |
| `-` | parent directory |
| edit a line | rename |
| add a line | create (`name/` = directory) |
| `dd` | delete (pending until `:w`) |
| `dd` then `p` in another listing | move |
| `:w` | confirmation sheet, then apply. Deletes go to Trash |

The planner lives in **QuillFS**: a buffer diff becomes `create` / `rename` / `delete` operations, with tests.

## Leader and pickers (Telescope-style)

Default leader is **Space**. Configurable in `~/.config/quill/config.toml`.

| Map | Action |
|---|---|
| `<leader>sf` | fuzzy files in the opened root (gitignore + hidden/VCS skipped) |
| `<leader>sg` | live grep; results are `file:line` plus snippet |
| `<leader>c` | add a comment (visual: wrap the selection) |
| `<leader>cr` | resolve the comment under the cursor |
| `<leader>ca` | code actions for the cursor or selection |
| `<leader>tt` | toggle light and dark |

`<leader>t*` is reserved for toggles. `tt` is the appearance toggle; other `t` sequences are left open. **⇧⌘L** is the same toggle, under View → Toggle Light/Dark.
| ⌘P | alias for find files |

**⌘K** opens the command palette: the same native picker, listing every command (open, save, find files, live grep, the directory buffer, focus mode, light/dark/system theme, LSP, config, and the rest). Each row’s shortcut sits on the right. Recently used commands stay at the top. It opens from normal or insert mode; Escape puts the previous mode and cursor back, and Return runs the selected command. File → Command Palette uses the same list as the menus and the leader and ex bindings.

The picker is a native panel that floats over the page, with a preview under the list.

**Picker insert mode** (opens here): type to filter, **Ctrl-n / Ctrl-p** or arrows move, Enter opens, **Esc** → picker normal.

**Picker normal mode:** `j`/`k` move, `gg`/`G` top/bottom, Enter opens, `i`/`a` back to insert, **Esc** or `q` closes.

Search is native (fuzzy subsequence matcher + line scan). If `rg` is on `PATH`, grep uses it and falls back otherwise.

`gr` uses the same picker: each row is `file:line` with the source line as the preview. Insert and normal mode are unchanged.

## Shell hooks

`shellCommands` binds a leader sequence to a shell command. Quill runs it in the workspace root, off the main thread. The last non-empty stdout line is a file path, optionally `path:line` or `path:line:col`, and Quill opens it. A non-zero exit prints the error on the status line. The command string is config; Quill has no built-in knowledge of it.

```toml
[shellCommands]
d = "rvn daily"
```

An inline table works too: `shellCommands = { d = "rvn daily" }`.

`<leader>d` runs `rvn daily`.

## Language servers

Generic LSP 3.17 over stdio. **No default server** and nothing vault-specific. If the command is missing, editing still works.

Example `~/.config/quill/config.toml` (also under `examples/config.toml`). If `config.toml` is missing and `config.json` is still there, Quill reads the JSON once, writes an equivalent `config.toml`, and says so on the status line. The JSON file is left in place.

```toml
# `font` empty, or a family that is not installed, uses the system font.

leader = " "
# system follows macOS. light and dark stay put. A later :theme or <leader>tt is remembered.
theme = "system"
columnWidth = 70
fontSize = 16
font = ""
shiftWidth = 2

[leaderMaps]
# Values are command ids. findFiles, liveGrep, codeAction, findReferences,
# goToDefinition, and toggleTheme still work.
sf = "search.files"
sg = "search.grep"

[shellCommands]
d = "rvn daily"

[[lsp.servers]]
name = "marksman"
command = "marksman"
arguments = ["server"]
extensions = [".md", ".markdown"]
languages = ["markdown"]
rootMarkers = [".git", ".marksman.toml"]
env = {}

[[lsp.servers]]
name = "rvn"
command = "rvn"
arguments = ["lsp"]
extensions = [".md", ".markdown"]
languages = ["markdown"]
rootMarkers = [".git"]
env = {}
```

`marksman` and `rvn lsp` are example command lines. Any other server is the same shape: set `command`, `arguments`, `extensions`, and `rootMarkers`.

Wired: `initialize`, `initialized`, `textDocument/didOpen|didChange|didSave|didClose`, completion, definition (`gd` / ⌘-click), references (`gr`), code action (`<leader>ca`), hover (`K`), `publishDiagnostics`, `workspace/executeCommand`. Edits in one turn share a single `didChange`. A chosen code action applies its `WorkspaceEdit` or runs its command. Server `workspace/applyEdit` is applied too. Those edits go through the engine and undo as one group. Server requests `workspace/configuration`, `workspace/workspaceFolders`, and capability registration are answered so generic servers can start. Edits for a file that is not the open buffer are left alone and reported on the status line.

## What is verified vs not

**Verified on Linux (`swift test`):** QuillVim (motions, operators, text objects, visual, `.` / undo, ex, leader, `-`, `gr`, `<leader>ca`, `<leader>c` / `<leader>cr` timeout, comment wrap/resolve undo), QuillMarkdown CriticMarkup comments (unclosed markers, code spans, fences, nested braces), QuillLSP JSON-RPC framing and a mock-server lifecycle (initialize, document sync, completion, definition, references, code action, executeCommand, applyEdit, hover, diagnostics, missing-server), launch-argument and shell-hook parsing, QuillFS diffs (create/rename/delete/move), QuillSearch fuzzy + grep + picker insert/normal, QuillTOML (the config subset: tables, strings, numbers, bools, arrays, inline tables, arrays of tables).

**Verified on macOS (`QuillAppTests` plus the launch smoke):** caret shape, scrolling, the writing column, directory buffers, table styling, inline image previews, the file picker, the command palette, and that a launched window can take a keystroke. Linux `swift test` does not run these.

**Unverified:** Trash deletes and a live language server. Check those in Xcode.

## Recommended next steps

1. Build `Quill.app` on a Mac and open a large note (10k lines) to confirm restyle + typing stay smooth.
2. Point `lsp.servers` at marksman or another markdown server and try `gd`, `K` (hover and diagnostics), and the diagnostic underline.
3. Walk an oil-style rename / `dd`+`p` move / `:w` confirm once on a throwaway folder.
4. Optional: visual-block and a marks/jumplist — deliberately out of v1.
