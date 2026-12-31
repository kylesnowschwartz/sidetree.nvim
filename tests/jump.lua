-- Run with: nvim --headless -u NONE -l tests/jump.lua
-- Drives the jump filter against the real index program on a scratch Git repository.
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.rtp:prepend(here)
vim.cmd 'runtime plugin/sidetree.lua'

local root = vim.fn.tempname()
for _, file in ipairs {
  '.gitignore',
  'README.md',
  'docs/README.md',
  'docs/guide/readers/notes.txt',
  'src/a/b/.gitignore',
  'src/init.lua',
  'build/README.md',
} do
  vim.fn.mkdir(vim.fs.dirname(root .. '/' .. file), 'p')
  vim.fn.writefile({ file == '.gitignore' and 'build/' or 'text' }, root .. '/' .. file)
end
root = vim.uv.fs_realpath(root)
vim.system({ 'git', 'init', '-q' }, { cwd = root }):wait()
vim.cmd.cd(root)

local sidetree = require 'sidetree'
local tree = require 'sidetree.tree'
local index = require 'sidetree.index'

local failures = 0
local function check(label, ok)
  failures = failures + (ok and 0 or 1)
  print((ok and 'ok   ' or 'FAIL ') .. label)
end
local function lines()
  return vim.api.nvim_buf_get_lines(tree.state.buf, 0, -1, false)
end
local function keys(text)
  vim.api.nvim_feedkeys(vim.api.nvim_replace_termcodes(text, true, false, true), 'xt', false)
  vim.wait(150)
end
--- Typing in insert mode from a script: set the input line and fire the change event.
local function type_query(text)
  vim.api.nvim_buf_set_lines(0, 0, -1, false, { text })
  vim.api.nvim_exec_autocmds('TextChangedI', { buffer = 0 })
  vim.wait(150)
end

vim.cmd.edit 'src/init.lua'
sidetree.reveal()
local scanned = false
index.on('scan', function(event)
  scanned = scanned or event.done
end)
vim.wait(5000, function()
  return scanned
end)
vim.wait(300)
check('index program is running', index.running())
check('git marks arrive: untracked file is marked', tree.state.git['README.md'] == '?')
local before = lines()
local cursor_before = vim.api.nvim_win_get_cursor(tree.win())

sidetree.actions.jump()
check(
  'input window is one row at the top of the sidebar',
  (function()
    local config = vim.api.nvim_win_get_config(0)
    return config.relative == 'win'
      and config.win == tree.win()
      and config.row == 0
      and config.height == 1
      and config.width == vim.api.nvim_win_get_width(tree.win())
  end)()
)

type_query 'rea'
check(
  'root README.md ranks first for "rea": ' .. tostring(lines()[2]),
  lines()[2]:find 'README.md$' ~= nil
)
check(
  'nested README.md is second, with its folder shown',
  lines()[3]:find 'README.md  docs$' ~= nil
)
check('gitignored build/README.md is left out', not vim.iter(lines()):any(function(line)
  return line:find 'build' ~= nil
end))

type_query 'gitig'
check(
  'root .gitignore ranks above the nested one',
  lines()[2]:find '%.gitignore$' and lines()[3]:find 'src/a/b$'
)

keys '<C-g>'
type_query 'rea'
check(
  'toggling ignored files brings build/README.md in',
  vim.iter(lines()):any(function(line)
    return line:find 'README.md  build' ~= nil
  end)
)
keys '<C-g>'

type_query 'rea'
keys '<C-n>'
check('next-result key moves the selection', vim.api.nvim_win_get_cursor(tree.win())[1] == 3)
keys '<CR>'
vim.wait(300)
check('Enter opens the selected file', vim.api.nvim_buf_get_name(0) == root .. '/docs/README.md')
check('Enter leaves the sidebar showing the tree again', lines()[1]:find '~' or lines()[1]:find '/')
check(
  'the opened file is revealed in the tree',
  (function()
    local row = tree.state.rows[vim.api.nvim_win_get_cursor(tree.win())[1] - 1]
    return row and row.rel == 'docs/README.md'
  end)()
)

sidetree.open()
local tree_before_escape = lines()
local cursor_before_escape = vim.api.nvim_win_get_cursor(tree.win())
sidetree.actions.jump()
type_query 'init'
keys '<Esc>'
vim.wait(100)
check('Escape restores the tree as it was', vim.deep_equal(lines(), tree_before_escape))
check(
  'Escape restores the cursor',
  vim.deep_equal(vim.api.nvim_win_get_cursor(tree.win()), cursor_before_escape)
)
check('Escape returns focus to the sidebar', vim.api.nvim_get_current_win() == tree.win())

local fileops = require 'sidetree.fileops'
tree.reveal(root .. '/src/init.lua')
vim.wait(300)
vim.ui.input = function(_, on_confirm)
  on_confirm 'src/brand_new.lua'
end
fileops.add(sidetree.current_node())
vim.wait(500)
check(
  'adding a file with the index running puts the cursor on it',
  sidetree.current_node() and sidetree.current_node().rel == 'src/brand_new.lua'
)

vim.fn.writefile({ 'x' }, root .. '/src/added_later.lua')
vim.wait(1500)
check(
  'a file created outside Neovim appears in the tree',
  vim.iter(lines()):any(function(line)
    return line:find 'added_later.lua' ~= nil
  end)
)

index.close()
vim.wait(200)
vim.fn.delete(root, 'rf')
local _ = before, cursor_before
if failures > 0 then
  print(failures .. ' failed')
  os.exit(1)
end
