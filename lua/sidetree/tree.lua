--- The sidebar window and the browsable tree drawn in it.
local M = {}

local api = vim.api
local uv = vim.uv
local index = require 'sidetree.index'
local config = require 'sidetree.config'

local ns = api.nvim_create_namespace 'sidetree'

---@class sidetree.Row
---@field rel string
---@field name string
---@field is_dir boolean
---@field depth integer
---@field ignored boolean

local state = {
  root = nil, ---@type string?
  buf = nil, ---@type integer?
  expanded = {}, ---@type table<string, boolean>
  children = {}, ---@type table<string, sidetree.Item[]>
  rows = {}, ---@type sidetree.Row[]
  git = {}, ---@type table<string, string> status code per changed path
  git_under = {}, ---@type table<string, string> most significant status beneath each directory
  hide_ignored = false,
  showing = 'tree', ---@type 'tree'|'jump'
  marked = nil, ---@type { rel: string, cut: boolean }?
}
M.state = state

--- Set by init.lua; called with each new sidebar buffer to bind its keys.
M.on_new_buffer = function(_) end

local git_significance = { ['?'] = 1, R = 2, A = 3, D = 4, M = 5, U = 6 }
local git_highlight = {
  ['?'] = 'SidetreeGitUntracked',
  R = 'SidetreeGitModified',
  A = 'SidetreeGitAdded',
  D = 'SidetreeGitDeleted',
  M = 'SidetreeGitModified',
  U = 'SidetreeGitConflict',
}
M.git_highlight = git_highlight

local default_highlights = {
  SidetreeRoot = 'Title',
  SidetreeDir = 'Directory',
  SidetreeFile = 'Normal',
  SidetreeIgnored = 'Comment',
  SidetreeDim = 'Comment',
  SidetreeMatch = 'Special',
  SidetreePlace1 = 'Function',
  SidetreePlace2 = 'String',
  SidetreePlace3 = 'Type',
  SidetreePlace4 = 'Constant',
  SidetreePlace5 = 'Identifier',
  SidetreePlace6 = 'PreProc',
  SidetreeGitUntracked = 'DiagnosticHint',
  SidetreeGitAdded = 'Added',
  SidetreeGitModified = 'Changed',
  SidetreeGitDeleted = 'Removed',
  SidetreeGitConflict = 'DiagnosticError',
}
for group, target in pairs(default_highlights) do
  api.nvim_set_hl(0, group, { link = target, default = true })
end

local nerd_font = vim.g.have_nerd_font ~= false
--- Directory glyphs: an expander arrow followed by a folder, each with a trailing space.
M.icons = nerd_font
    and {
      closed = '\u{f460} \u{e5ff} ',
      open = '\u{f47c} \u{e5fe} ',
      folder_open = '\u{e5fe} ',
    }
  or { closed = '▸ ', open = '▾ ', folder_open = '▾ ' }
--- Files are indented to line up with the folder glyph, past the expander arrow.
local file_indent = nerd_font and '  ' or ''

--- A stable colour for a top-level folder, so entries from different parts of the project
--- can be told apart at a glance.
---@param top string name of a top-level folder
---@return string highlight group
function M.place_highlight(top)
  local hash = 0
  for i = 1, #top do
    hash = (hash * 31 + top:byte(i)) % 2147483647
  end
  return 'SidetreePlace' .. (hash % 6 + 1)
end

---@param name string
---@return string icon including trailing space, or two spaces
---@return string? highlight
function M.file_icon(name)
  local ok, devicons = pcall(require, 'nvim-web-devicons')
  if not ok then
    return '  ', nil
  end
  local icon, highlight = devicons.get_icon(name, name:match '%.([^.]+)$', { default = true })
  return (icon or ' ') .. ' ', highlight
end

---@return integer? window showing the sidebar in the current tab
function M.win()
  if not (state.buf and api.nvim_buf_is_valid(state.buf)) then
    return nil
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if api.nvim_win_get_buf(win) == state.buf then
      return win
    end
  end
end

---@param rel string
---@return string absolute
function M.absolute(rel)
  return rel == '' and state.root or (state.root .. '/' .. rel)
end

---@param path string absolute
---@return string? rel nil when the path is outside the root
function M.relative(path)
  path = uv.fs_realpath(path) or path
  if path == state.root then
    return ''
  end
  if path:sub(1, #state.root + 1) == state.root .. '/' then
    return path:sub(#state.root + 2)
  end
end

---@param rel string
---@return string parent '' for top-level entries
function M.parent(rel)
  return rel:match '^(.*)/[^/]*$' or ''
end

---@class sidetree.Draw
---@field lines string[]
---@field highlights { [1]: integer, [2]: integer, [3]: integer, [4]: string }[] row, start col, end col, group (0-based)
---@field right { [1]: integer, [2]: string, [3]: string }[] row, text, group: text at the right edge

--- Replace the sidebar buffer's contents.
---@param draw sidetree.Draw
function M.set_lines(draw)
  local buf = state.buf
  vim.bo[buf].modifiable = true
  api.nvim_buf_set_lines(buf, 0, -1, false, draw.lines)
  vim.bo[buf].modifiable = false
  api.nvim_buf_clear_namespace(buf, ns, 0, -1)
  for _, h in ipairs(draw.highlights) do
    api.nvim_buf_set_extmark(buf, ns, h[1], h[2], { end_col = h[3], hl_group = h[4] })
  end
  for _, r in ipairs(draw.right) do
    api.nvim_buf_set_extmark(buf, ns, r[1], 0, {
      virt_text = { { r[2], r[3] } },
      virt_text_pos = 'right_align',
    })
  end
end

local function collect_rows(dir, depth, rows)
  for _, item in ipairs(state.children[dir] or {}) do
    if not (state.hide_ignored and item.ignored) then
      local rel = dir == '' and item.name or (dir .. '/' .. item.name)
      local is_dir = index.is_dir(item)
      rows[#rows + 1] = {
        rel = rel,
        name = item.name,
        is_dir = is_dir,
        depth = depth,
        ignored = item.ignored or false,
      }
      if is_dir and state.expanded[rel] then
        collect_rows(rel, depth + 1, rows)
      end
    end
  end
end

---@return string? rel path of the row under the cursor
local function cursor_rel(win)
  local row = state.rows[api.nvim_win_get_cursor(win)[1] - 1]
  return row and row.rel
end

---@param win integer
---@param rel string
---@return boolean found
local function move_cursor_to(win, rel)
  for i, row in ipairs(state.rows) do
    if row.rel == rel then
      api.nvim_win_set_cursor(win, { i + 1, row.depth * 2 })
      return true
    end
  end
  return false
end

--- Redraw the tree. Does nothing while the jump filter owns the buffer.
function M.render()
  if state.showing ~= 'tree' or not (state.buf and api.nvim_buf_is_valid(state.buf)) then
    return
  end
  local win = M.win()
  local keep = win and cursor_rel(win)

  local rows = {}
  collect_rows('', 0, rows)
  state.rows = rows

  local draw = { lines = { vim.fn.fnamemodify(state.root, ':~') }, highlights = {}, right = {} }
  draw.highlights[1] = { 0, 0, #draw.lines[1], 'SidetreeRoot' }
  for i, row in ipairs(rows) do
    local indent = string.rep('  ', row.depth)
    local icon, icon_highlight
    if row.is_dir then
      icon, icon_highlight =
        state.expanded[row.rel] and M.icons.open or M.icons.closed, 'SidetreeDir'
    else
      icon, icon_highlight = M.file_icon(row.name)
      indent = indent .. file_indent
    end
    local status = row.is_dir and state.git_under[row.rel] or state.git[row.rel]
    local name_highlight = row.ignored and 'SidetreeIgnored'
      or (status and git_highlight[status])
      or (row.is_dir and 'SidetreeDir' or 'SidetreeFile')
    local icon_start = #indent
    local name_start = icon_start + #icon
    draw.lines[i + 1] = indent .. icon .. row.name
    if icon_highlight and not row.ignored then
      draw.highlights[#draw.highlights + 1] = { i, icon_start, name_start, icon_highlight }
    end
    draw.highlights[#draw.highlights + 1] =
      { i, name_start, name_start + #row.name, name_highlight }

    local mark = state.marked
        and state.marked.rel == row.rel
        and (state.marked.cut and 'cut ' or 'copy ')
      or ''
    if status and not row.is_dir then
      draw.right[#draw.right + 1] = { i, mark .. status, git_highlight[status] }
    elseif mark ~= '' then
      draw.right[#draw.right + 1] = { i, mark, 'SidetreeDim' }
    end
  end
  M.set_lines(draw)

  if win and keep then
    move_cursor_to(win, keep)
  end
end

---@param dir string relative
---@param done? fun()
function M.load(dir, done)
  local root = state.root
  index.list(dir, function(items)
    if state.root ~= root then
      return
    end
    state.children[dir] = items
    if done then
      done()
    end
  end)
end

local function refresh_git()
  local root = state.root
  index.request('git', {}, function(response)
    if state.root ~= root or response.error then
      return
    end
    state.git = {}
    state.git_under = {}
    for path, status in pairs(response.entries or {}) do
      path = path:gsub('/$', '')
      state.git[path] = status
      local dir = M.parent(path)
      while true do
        local known = state.git_under[dir]
        if known and git_significance[known] >= (git_significance[status] or 0) then
          break
        end
        state.git_under[dir] = status
        if dir == '' then
          break
        end
        dir = M.parent(dir)
      end
    end
    M.render()
  end)
end

--- Re-read the given directories (or every loaded one) from disk and redraw.
---@param dirs? string[]
---@param done? fun() called after the redraw
function M.refresh(dirs, done)
  local waiting = 1
  local function finished()
    waiting = waiting - 1
    if waiting == 0 then
      M.render()
      if done then
        done()
      end
    end
  end
  for _, dir in ipairs(dirs or vim.tbl_keys(state.children)) do
    if state.children[dir] then
      waiting = waiting + 1
      M.load(dir, finished)
    end
  end
  finished()
  refresh_git()
end

local function set_root(dir)
  state.root = dir
  state.expanded = {}
  state.children = {}
  state.git = {}
  state.git_under = {}
  state.marked = nil
  index.open(dir)
  M.load('', M.render)
  refresh_git()
end

index.on('changed', function(event)
  -- `all` means the index was rebuilt, so every loaded directory may be stale.
  M.refresh(not event.all and event.dirs or nil)
end)
index.on('git', refresh_git)

local function create_buffer()
  local buf = api.nvim_create_buf(false, true)
  vim.bo[buf].buftype = 'nofile'
  vim.bo[buf].bufhidden = 'hide'
  vim.bo[buf].swapfile = false
  vim.bo[buf].modifiable = false
  vim.bo[buf].filetype = 'sidetree'
  state.buf = buf
  M.on_new_buffer(buf)
end

local sidebar_window_options = {
  winfixwidth = true,
  number = false,
  relativenumber = false,
  signcolumn = 'no',
  foldcolumn = '0',
  statuscolumn = '',
  wrap = false,
  cursorline = true,
  spell = false,
  list = false,
}

--- Give a window that was split off the sidebar, or that used to be the sidebar, the
--- user's own settings back: a split copies every setting of the window it came from.
---@param win integer
local function restore_user_window_options(win)
  for name in pairs(sidebar_window_options) do
    vim.wo[win][0][name] = vim.go[name]
  end
end

--- Show the sidebar (creating it if needed) and focus it.
function M.open()
  local cwd = uv.fs_realpath(vim.fn.getcwd()) or vim.fn.getcwd()
  if not (state.buf and api.nvim_buf_is_valid(state.buf)) then
    create_buffer()
  end
  local win = M.win()
  if not win then
    local options = config.options
    vim.cmd(
      (options.side == 'right' and 'botright' or 'topleft')
        .. ' vertical '
        .. options.width
        .. 'split'
    )
    win = api.nvim_get_current_win()
    api.nvim_win_set_buf(win, state.buf)
    for name, value in pairs(sidebar_window_options) do
      -- Local-only, so the values used for new windows stay the user's own.
      vim.wo[win][0][name] = value
    end
  else
    api.nvim_set_current_win(win)
  end
  if state.root ~= cwd then
    set_root(cwd)
  else
    -- The buffer may have been deleted and recreated since the last draw.
    M.render()
  end
end

function M.close()
  local win = M.win()
  if win then
    if #api.nvim_tabpage_list_wins(0) == 1 then
      vim.cmd 'enew'
      restore_user_window_options(win)
    else
      api.nvim_win_close(win, true)
    end
  end
end

---@return sidetree.Node?
function M.node_at_cursor()
  local win = M.win()
  if not win or state.showing ~= 'tree' then
    return nil
  end
  local row = state.rows[api.nvim_win_get_cursor(win)[1] - 1]
  if not row then
    return nil
  end
  return { path = M.absolute(row.rel), rel = row.rel, name = row.name, is_dir = row.is_dir }
end

---@param rel string
function M.toggle_dir(rel)
  if state.expanded[rel] then
    state.expanded[rel] = nil
    M.render()
  else
    state.expanded[rel] = true
    if state.children[rel] then
      M.render()
    else
      M.load(rel, M.render)
    end
  end
end

--- Collapse the directory under the cursor, or move to the parent of a file or closed directory.
function M.close_dir()
  local node, win = M.node_at_cursor(), M.win()
  if not (node and win) then
    return
  end
  if node.is_dir and state.expanded[node.rel] then
    M.toggle_dir(node.rel)
  else
    move_cursor_to(win, M.parent(node.rel))
  end
end

local last_file_win ---@type integer?
api.nvim_create_autocmd('WinEnter', {
  group = api.nvim_create_augroup('sidetree_last_file_window', {}),
  callback = function()
    local win = api.nvim_get_current_win()
    if
      api.nvim_win_get_config(win).relative == ''
      and vim.bo[api.nvim_win_get_buf(win)].buftype == ''
    then
      last_file_win = win
    end
  end,
})

--- A window to open files in: the last ordinary window used, else any ordinary window.
---@return integer? win
local function file_window()
  local sidebar = M.win()
  local function usable(win)
    return win ~= 0
      and win ~= sidebar
      and api.nvim_win_is_valid(win)
      and api.nvim_win_get_tabpage(win) == api.nvim_get_current_tabpage()
      and api.nvim_win_get_config(win).relative == ''
      and vim.bo[api.nvim_win_get_buf(win)].buftype == ''
  end
  if last_file_win and usable(last_file_win) then
    return last_file_win
  end
  for _, win in ipairs(api.nvim_tabpage_list_wins(0)) do
    if usable(win) then
      return win
    end
  end
end

--- Open a file beside the sidebar.
---@param path string absolute
---@param how? 'edit'|'split'|'vsplit'
function M.open_file(path, how)
  local target = file_window()
  if target then
    api.nvim_set_current_win(target)
    vim.cmd((how or 'edit') .. ' ' .. vim.fn.fnameescape(path))
  else
    -- Only the sidebar is open: give the file the rest of the screen.
    local options = config.options
    vim.cmd(
      (options.side == 'right' and 'topleft' or 'botright')
        .. ' vertical split '
        .. vim.fn.fnameescape(path)
    )
    restore_user_window_options(api.nvim_get_current_win())
    local sidebar = M.win()
    if sidebar then
      api.nvim_win_set_width(sidebar, options.width)
    end
  end
end

--- Expand the tree down to `path` and put the cursor on it.
---@param path string absolute
---@param focus? boolean move into the sidebar window (default true)
function M.reveal(path, focus)
  local rel = M.relative(path)
  if not rel or rel == '' then
    return
  end
  local dirs = vim.split(M.parent(rel), '/', { plain = true, trimempty = true })
  local function finish()
    M.render()
    local win = M.win()
    if win then
      move_cursor_to(win, rel)
      if focus ~= false then
        api.nvim_set_current_win(win)
      end
    end
  end
  local function expand(i, dir)
    if i > #dirs then
      return finish()
    end
    dir = dir == '' and dirs[i] or (dir .. '/' .. dirs[i])
    state.expanded[dir] = true
    if state.children[dir] then
      expand(i + 1, dir)
    else
      M.load(dir, function()
        expand(i + 1, dir)
      end)
    end
  end
  if state.children[''] then
    expand(1, '')
  else
    M.load('', function()
      expand(1, '')
    end)
  end
end

return M
