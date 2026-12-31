-- Run with: nvim --headless -u NONE -l tests/browse_and_fileops.lua
-- Exercises browsing and file operations against a scratch directory, without the index
-- program (directory listing falls back to Lua).
local here = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h')
vim.opt.rtp:prepend(here)
vim.cmd 'runtime plugin/sidetree.lua'

local root = vim.fn.tempname()
vim.fn.mkdir(root .. '/src/deep', 'p')
root = vim.uv.fs_realpath(root)
vim.fn.writefile({ 'one' }, root .. '/src/deep/one.txt')
vim.fn.writefile({ 'top' }, root .. '/top.txt')
vim.cmd.cd(root)

require('sidetree').setup { index_cmd = '/nonexistent' }
local sidetree = require 'sidetree'
local tree = require 'sidetree.tree'
local fileops = require 'sidetree.fileops'

local failures = 0
local function check(label, ok)
  if not ok then
    failures = failures + 1
  end
  print((ok and 'ok   ' or 'FAIL ') .. label)
end
local function lines()
  return vim.api.nvim_buf_get_lines(tree.state.buf, 0, -1, false)
end
local function shown(name)
  return vim.iter(lines()):any(function(line)
    return line:find(name, 1, true) ~= nil
  end)
end
--- Answer the next vim.ui.input prompt with `text`.
local function answer(text)
  vim.ui.input = function(_, on_confirm)
    on_confirm(text)
  end
end
local function settle()
  vim.wait(200)
end

vim.cmd.edit 'top.txt'
sidetree.reveal(root .. '/src/deep/one.txt')
settle()
check('reveal expands to a nested file', shown 'one.txt')
check('cursor is on the revealed file', sidetree.current_node().rel == 'src/deep/one.txt')
check('directories sort before files', lines()[2]:find 'src' and lines()[#lines()]:find 'top.txt')

answer 'src/new/made.txt'
fileops.add(sidetree.current_node())
settle()
check(
  'add creates the file and missing parents',
  vim.uv.fs_stat(root .. '/src/new/made.txt') ~= nil
)
check('add reveals the new file', sidetree.current_node().rel == 'src/new/made.txt')

vim.cmd.wincmd 'p'
vim.cmd.edit 'src/new/made.txt'
local buf = vim.api.nvim_get_current_buf()
sidetree.reveal()
settle()
answer 'renamed.txt'
fileops.rename(sidetree.current_node())
settle()
check(
  'rename moves the file',
  vim.uv.fs_stat(root .. '/src/new/renamed.txt') and not vim.uv.fs_stat(root .. '/src/new/made.txt')
)
check(
  'rename follows the open buffer',
  vim.api.nvim_buf_get_name(buf) == root .. '/src/new/renamed.txt'
)
check('rename is shown in the tree', shown 'renamed.txt' and not shown 'made.txt')

vim.api.nvim_buf_set_lines(buf, 0, -1, false, { 'unsaved edit' })
answer 'again.txt'
fileops.rename(sidetree.current_node())
settle()
check(
  'rename leaves unsaved edits unsaved',
  vim.bo[buf].modified and vim.fn.readfile(root .. '/src/new/again.txt')[1] ~= 'unsaved edit'
)
vim.api.nvim_buf_call(buf, function()
  vim.cmd 'silent write!'
end)
answer 'renamed.txt'
fileops.rename(sidetree.current_node())
settle()

answer 'moved/renamed.txt'
fileops.move(sidetree.current_node())
settle()
check('move creates the target directory', vim.uv.fs_stat(root .. '/moved/renamed.txt') ~= nil)

fileops.mark(sidetree.current_node(), false)
tree.reveal(root .. '/src/deep/one.txt')
settle()
fileops.paste(sidetree.current_node())
settle()
check(
  'copy then paste puts a copy beside the cursor file',
  vim.uv.fs_stat(root .. '/src/deep/renamed.txt') and vim.uv.fs_stat(root .. '/moved/renamed.txt')
)

answer 'top.txt'
fileops.copy(sidetree.current_node())
settle()
check('copy refuses to overwrite', vim.fn.readfile(root .. '/top.txt')[1] == 'top')

vim.fn.confirm = function()
  return 1
end
vim.fn.executable = function()
  return 0 -- force the permanent delete path so the test leaves nothing in the trash
end
tree.reveal(root .. '/src/deep/one.txt')
settle()
fileops.delete(sidetree.current_node())
settle()
check('delete removes the file', not vim.uv.fs_stat(root .. '/src/deep/one.txt'))
check('delete is shown in the tree', not shown 'one.txt')

sidetree.actions.open(sidetree.current_node())
check('open puts the file in the other window', vim.api.nvim_get_current_win() ~= tree.win())

vim.cmd 'bdelete'
sidetree.open()
vim.api.nvim_buf_delete(tree.state.buf, { force = true })
sidetree.open()
settle()
check('the tree is redrawn after its buffer is deleted', shown 'top.txt')

vim.o.number = true
vim.cmd.only()
sidetree.actions.open { path = root .. '/top.txt', rel = 'top.txt', name = 'top.txt', is_dir = false }
check(
  'a file opened from a lone sidebar keeps the user window settings',
  vim.api.nvim_get_current_win() ~= tree.win() and vim.wo.number and not vim.wo.cursorline
)

vim.fn.delete(root, 'rf')
if failures > 0 then
  print(failures .. ' failed')
  os.exit(1)
end
