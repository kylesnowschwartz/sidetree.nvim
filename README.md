# sidetree.nvim

A file tree sidebar for Neovim with a fast, ranked jump filter.

Press `/` in the tree and type part of a file name. The sidebar shows a ranked list of
matching files from the whole project, best match first, with each file's folder dimmed
beside its name. Enter opens the file and reveals it in the tree; Escape puts the tree
back as it was.

Status: early. Tested on macOS with Neovim 0.13-dev only.

## How it works

The plugin has two parts:

- `lua/` draws the sidebar, binds keys and runs file operations inside Neovim.
- `index/` is a separate program written in [Blood](https://blood-lang.org). It walks the
  project once into memory, watches it for changes, ranks matches for the jump filter and
  reads Git status. Neovim talks to it over stdin and stdout; `docs/protocol.md` describes
  the messages.

If the index program is missing or exits, the tree still browses and file operations still
work. The jump filter, Git marks and live updates need it.

## Install

The index program is built from source, so the [Blood](https://blood-lang.org) compiler
must be installed (0.0.28 at the time of writing). With lazy.nvim:

    {
      'kylesnowschwartz/sidetree.nvim',
      build = function(plugin)
        require('sidetree.build').run(plugin.dir)
      end,
      cmd = 'Sidetree',
      keys = { { '\\', '<cmd>Sidetree reveal<CR>' } },
    }

The build step looks for `blood` on `PATH` and in `~/.blood/bin`. To build by hand:

    cd index && blood build --release -o sidetree-index

`:checkhealth sidetree` reports whether the index program was found.

## Use

`:Sidetree` toggles the sidebar. `:Sidetree reveal` opens it with the cursor on the
current file. Subcommands: `toggle`, `open`, `close`, `reveal`.

Keys in the sidebar (press `?` to list them):

| Key | Action |
| --- | --- |
| `Enter`, `o`, `l` | Open the file, or expand or collapse the directory |
| `h` | Collapse the directory, or go to the parent |
| `s`, `S` | Open in a vertical or horizontal split |
| `/` | Jump filter |
| `a`, `r`, `m`, `c`, `d` | Add, rename, move, copy, delete |
| `Y`, `x`, `p` | Mark to copy, mark to cut, paste into the directory at the cursor |
| `I` | Hide or show gitignored entries |
| `R` | Re-read from disk |
| `q` | Close the sidebar |

Keys in the jump filter: `Ctrl-n`/`Down` and `Ctrl-p`/`Up` move the selection, `Ctrl-g`
includes or leaves out gitignored files, Enter opens, Escape cancels.

Delete moves the entry to the system trash when a `trash` command is installed, and
deletes permanently otherwise. It asks first either way.

## Configure

`setup()` is optional. Options and defaults are in `lua/sidetree/config.lua`. A mapping is
an action name, `false` to remove the key, or a function that receives the node under the
cursor (`path`, `rel`, `name`, `is_dir`):

    require('sidetree').setup {
      width = 40,
      mappings = {
        ['y'] = function(node) vim.fn.setreg('+', node.path) end,
        ['q'] = false,
      },
    }

## Test

    nvim --headless -u NONE -l tests/browse_and_fileops.lua
    nvim --headless -u NONE -l tests/jump.lua        # needs the built index program
    cd index && blood test
