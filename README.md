# diff-ribbons.nvim

See which blocks correspond across two Neovim diff windows. Colored ribbons
connect changes across the center gutter and narrow to a point for an insertion
or deletion. Each pane shows its own lines without dashed placeholders. The
panes still use native diff highlighting, navigation, and editing.

Moved blocks get a separate ribbon connecting their old and new locations.
Detection looks for matching text in different diff hunks, ignoring indentation
and trailing whitespace. It needs a unique match of at least three nonblank
lines and leaves ambiguous repeats alone.

Inspired by [Zonvie's diff ribbons](https://github.com/akiyosi/zonvie/tree/main/contrib/shaders#diff_ribbonsglsl).
In Kitty or WezTerm on Linux, ribbons are drawn at pixel resolution with smooth
edges and hairline outlines. The gutter follows your colorscheme, including
transparent backgrounds. Other terminals and GUIs use character ribbons
with native diff alignment and filler. No Zonvie required.

## Install and configure

Requires Neovim 0.12+. Install with the plugin manager you already use:

```lua
vim.pack.add({ "https://github.com/nukkua/diff-ribbons.nvim" })
```

Petal and Sepal pick it up when installed on the runtime path. For your own
integration, call `require("diff_ribbons").attach(before_win, after_win)` after
turning on native diff mode in two adjacent, side-by-side splits. It returns a
function to close the gutter, or `nil` if it cannot open a gutter.
Closing either pane also closes the gutter.

### Hunk actions

When an integration supplies actions, put the cursor on a changed line and use
`:DiffRibbonsApply` or `:DiffRibbonsRevert` on the ribbon's hunk. The
integration decides where the change goes; the renderer itself does not write
or stage anything. A move connector is visual only: its source and destination
remain separate hunks.

```lua
require("diff_ribbons").attach(before_win, after_win, {
  actions = { apply = on_apply, revert = on_revert },
})
```

Both callbacks receive `{ before = { buf, start, count }, after = { buf, start, count } }`
with named fields. `start` is a zero-based line index; `count = 0` is an
insertion point. `copy_hunk(hunk, target_buf, reverse)` makes an undoable edit
and returns `nil, reason` if the range overlaps existing target changes.

### Hunk decorations

Pass `{ decorate = function(hunk) ... end }` to `attach`. For visible
ordinary hunks (not move connectors), the callback receives the same
ranges as an action and can return `{ faded = true }` to draw a thin
connector without changing the code highlights. Call `refresh()` on the
module after the decoration data changes.

`get_hunks(before_lines, after_lines[, diffopt])` returns the same hunk
ranges without the `buf` fields. It uses the current `vim.o.diffopt` by
default; capture it while the review is active because compact mode can
temporarily remove `linematch`. Over-limit inputs return an empty list.

### Renderer settings

```lua
require("diff_ribbons").setup({ width = 9, compact = true, kitty = true })
```

`width` is the number of gutter columns (3–25). In the pixel view, `compact` temporarily removes
`filler` and `linematch` (which implies filler) from Neovim's global `diffopt`
while an attached two-pane diff is the active tab. It hides the right pane's
number, sign, fold and status columns so the ribbons can meet the code. The
plugin restores `diffopt` when you leave the tab and the columns when the gutter
closes. Set `compact = false` to use aligned character ribbons even in Kitty
or WezTerm.

The pixel renderer activates for compact diffs in Kitty and WezTerm on Linux
(x86-64 or arm64) with `termguicolors`. Direct sessions can continue the
outlines over the changed code. In Kitty 0.28+ under tmux, pixel ribbons are
drawn in the gutter when a single Kitty client is attached and reports cell
pixel dimensions. For tmux 3.3 and newer, add to your tmux config:

```tmux
set -g allow-passthrough on
set -g focus-events on
```

Passthrough allows the image upload; focus events refresh it when you return
to the pane. With no graphics, under screen, or over SSH, the renderer uses
aligned character ribbons. Set `kitty = false` to force character ribbons
while retaining your chosen `compact` setting.

If a curve looks stepped in Kitty, run `:DiffRibbonsStatus` with the diff
open to see which renderer is active and why it fell back, if it did.

The code blocks and their ribbons share backgrounds from your colorscheme:

| Group | Default link |
| --- | --- |
| `DiffRibbonsAdd` | `DiffAdd` |
| `DiffRibbonsChange` | `DiffChange` |
| `DiffRibbonsDelete` | `DiffDelete` |
| `DiffRibbonsMoved` | `DiffText` |
| `DiffRibbonsFaded` | `Comment` |
| `DiffRibbonsGutter` | `Normal` |

A moved or faded ribbon uses its highlight's background, or its foreground
if no background is set. Their code keeps the native diff highlights.

A colorscheme can define these groups directly. Otherwise, to override one,
set it after loading your colorscheme (or in your own `ColorScheme` handler):

```lua
vim.api.nvim_set_hl(0, "DiffRibbonsDelete", { bg = "#542f38" })
```

For very large buffers (over 25,000 lines or 2 MiB per side), native diff works
but the gutter doesn't compute ribbons. The gutter follows the internal diff
options; custom external diff or diff anchors may differ from its pairing.

Run the tests with `nvim -l tests/run.lua`.
