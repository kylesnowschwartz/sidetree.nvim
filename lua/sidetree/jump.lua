--- The jump filter: type part of a file name, get a ranked list in the sidebar, Enter opens it.
--- The input is a one-row borderless window over the sidebar's first line, and results
--- replace the tree in the sidebar buffer until the filter is closed.
local M = {}

local api = vim.api
local index = require 'sidetree.index'
local config = require 'sidetree.config'
local tree = require 'sidetree.tree'

local ns = api.nvim_create_namespace 'sidetree_jump'
local result_limit = 100

---@class sidetree.JumpItem
---@field path string relative to the root
---@field positions integer[] 0-based byte offsets of matched characters in `path`
---@field git? string

local session ---@type { input_buf: integer, input_win: integer, tree_win: integer, view: table, items: sidetree.JumpItem[], total: integer, selected: integer, latest_request: integer, include_ignored: boolean, panel_buf: integer?, panel_win: integer? }?

local ellipsis = '…'

---@class sidetree.PlacePiece
---@field text string
---@field offset? integer byte offset of the text within the result's path; nil for filler
---@field top? boolean this piece is the top-level folder

--- A result's folder, shortened to fit `room` columns. The top-level folder is kept the
--- longest, because it tells apart same-named files from different parts of the project;
--- the middle goes first, then the tail of the nearest folder.
---@param dir string folder path, '' for the root
---@param room integer display columns available
---@return sidetree.PlacePiece[]
local function place_pieces(dir, room)
  local width = vim.fn.strdisplaywidth
  if dir == '' or room < 4 then
    return {}
  end
  local top = dir:match '^[^/]+'
  local rest = dir:sub(#top + 1)
  if width(dir) <= room then
    return { { text = top, offset = 0, top = true }, { text = rest, offset = #top } }
  end
  if rest == '' then
    return {
      { text = vim.fn.strcharpart(top, 0, room - 1), offset = 0, top = true },
      { text = ellipsis },
    }
  end
  local nearest = dir:match '[^/]+$'
  local pieces = { { text = vim.fn.strcharpart(top, 0, room - 2), offset = 0, top = true } }
  local left = room - width(pieces[1].text) - 2 -- for '/…'
  pieces[2] = { text = '/' .. ellipsis }
  if left >= 4 then
    local shown = vim.fn.strcharpart(nearest, 0, left - 1)
    local cut = shown ~= nearest
    pieces[3] = { text = '/' }
    pieces[4] =
      { text = cut and vim.fn.strcharpart(shown, 0, left - 2) or shown, offset = #dir - #nearest }
    if cut then
      pieces[5] = { text = ellipsis }
    end
  end
  return pieces
end

local panel_ns = api.nvim_create_namespace 'sidetree_jump_panel'

---@return integer rows the place panel may use, separator included
local function panel_room(tree_win)
  return math.max(4, math.floor(api.nvim_win_get_height(tree_win) / 3))
end

local function hide_panel()
  local s = assert(session)
  if s.panel_win and api.nvim_win_is_valid(s.panel_win) then
    api.nvim_win_close(s.panel_win, true)
  end
  s.panel_win = nil
end

--- Show where the selected result sits in the tree, in a strip at the bottom of the sidebar.
local function draw_panel()
  local s = assert(session)
  local item = s.items[s.selected]
  if not (config.options.jump_place_panel and item and api.nvim_win_is_valid(s.tree_win)) then
    return hide_panel()
  end
  local width = api.nvim_win_get_width(s.tree_win)
  local segments = vim.split(item.path, '/', { plain = true })
  local lines, highlights = { string.rep('─', width) }, { { 0, 'SidetreeDim' } }
  local room = panel_room(s.tree_win) - 1
  -- Too deep to fit: keep the top two folders and the nearest ones, and elide the middle.
  local skip_from, skip_to = 0, -1
  if #segments > room then
    skip_from, skip_to = 3, #segments - (room - 3)
  end
  for depth, segment in ipairs(segments) do
    local indent = string.rep('  ', depth - 1)
    if depth == skip_from then
      lines[#lines + 1] = indent .. ellipsis
      highlights[#highlights + 1] = { #lines - 1, 'SidetreeDim' }
    elseif depth < skip_from or depth > skip_to then
      local is_file = depth == #segments
      local icon = is_file and tree.file_icon(segment) or tree.icons.folder_open
      lines[#lines + 1] = indent .. icon .. segment
      highlights[#highlights + 1] = {
        #lines - 1,
        is_file and 'SidetreeFile'
          or (depth == 1 and config.options.jump_colors_top_folder and tree.place_highlight(segment))
          or 'SidetreeDir',
      }
    end
  end

  if not (s.panel_buf and api.nvim_buf_is_valid(s.panel_buf)) then
    s.panel_buf = api.nvim_create_buf(false, true)
    vim.bo[s.panel_buf].bufhidden = 'wipe'
  end
  api.nvim_buf_set_lines(s.panel_buf, 0, -1, false, lines)
  api.nvim_buf_clear_namespace(s.panel_buf, panel_ns, 0, -1)
  for _, h in ipairs(highlights) do
    api.nvim_buf_set_extmark(
      s.panel_buf,
      panel_ns,
      h[1],
      0,
      { end_row = h[1] + 1, hl_group = h[2] }
    )
  end
  local placement = {
    relative = 'win',
    win = s.tree_win,
    anchor = 'SW',
    row = api.nvim_win_get_height(s.tree_win),
    col = 0,
    width = width,
    height = #lines,
  }
  if s.panel_win and api.nvim_win_is_valid(s.panel_win) then
    api.nvim_win_set_config(s.panel_win, placement)
  else
    placement.style = 'minimal'
    placement.border = 'none'
    placement.focusable = false
    placement.noautocmd = true
    placement.zindex = 55
    s.panel_win = api.nvim_open_win(s.panel_buf, false, placement)
    vim.wo[s.panel_win].winhighlight = 'NormalFloat:Normal'
  end
  -- Keep the selected row clear of the panel.
  vim.wo[s.tree_win][0].scrolloff = #lines
end

local function draw()
  local s = assert(session)
  local sidebar_width = api.nvim_win_get_width(s.tree_win)
  -- Line 1 stays empty: the input window sits on top of it.
  local out = { lines = { '' }, highlights = {}, right = {} }
  for i, item in ipairs(s.items) do
    local name = item.path:match '[^/]*$'
    local name_offset = #item.path - #name
    local dir = item.path:sub(1, math.max(name_offset - 1, 0))
    local icon, icon_highlight = tree.file_icon(name)
    local name_start = #icon
    local line = icon .. name
    if icon_highlight then
      out.highlights[#out.highlights + 1] = { i, 0, name_start, icon_highlight }
    end
    local name_highlight = item.git and tree.git_highlight[item.git] or 'SidetreeFile'
    out.highlights[#out.highlights + 1] = { i, name_start, name_start + #name, name_highlight }

    local matched = {}
    for _, position in ipairs(item.positions or {}) do
      matched[position] = true
      if position >= name_offset then
        local col = name_start + position - name_offset
        out.highlights[#out.highlights + 1] = { i, col, col + 1, 'SidetreeMatch' }
      end
    end

    local pieces = place_pieces(dir, sidebar_width - vim.fn.strdisplaywidth(line) - 2)
    if #pieces > 0 then
      line = line .. '  '
    end
    for _, piece in ipairs(pieces) do
      local col = #line
      line = line .. piece.text
      local group = piece.top
          and config.options.jump_colors_top_folder
          and tree.place_highlight(dir:match '^[^/]+')
        or 'SidetreeDim'
      out.highlights[#out.highlights + 1] = { i, col, col + #piece.text, group }
      for k = 0, piece.offset and #piece.text - 1 or -1 do
        if matched[piece.offset + k] then
          out.highlights[#out.highlights + 1] = { i, col + k, col + k + 1, 'SidetreeMatch' }
        end
      end
    end
    out.lines[i + 1] = line
  end
  if config.options.jump_place_panel then
    -- Blank rows let the last results scroll up above the panel.
    for _ = 1, panel_room(s.tree_win) do
      out.lines[#out.lines + 1] = ''
    end
  end
  tree.set_lines(out)

  s.selected = math.min(math.max(s.selected, 1), math.max(#s.items, 1))
  if api.nvim_win_is_valid(s.tree_win) then
    api.nvim_win_set_cursor(s.tree_win, { #s.items > 0 and s.selected + 1 or 1, 0 })
  end
  draw_panel()

  api.nvim_buf_clear_namespace(s.input_buf, ns, 0, -1)
  api.nvim_buf_set_extmark(s.input_buf, ns, 0, 0, {
    virt_text = { { '/ ', 'SidetreeDim' } },
    virt_text_pos = 'inline',
    right_gravity = false,
  })
  local count = #s.items == 0 and ''
    or (s.total > #s.items and (#s.items .. ' of ' .. s.total) or tostring(s.total))
  api.nvim_buf_set_extmark(s.input_buf, ns, 0, 0, {
    virt_text = { { (s.include_ignored and '+ignored ' or '') .. count, 'SidetreeDim' } },
    virt_text_pos = 'right_align',
  })
end

local function query()
  local s = assert(session)
  local text = api.nvim_buf_get_lines(s.input_buf, 0, 1, false)[1] or ''
  if text == '' then
    s.latest_request = s.latest_request + 1
    s.items, s.total = {}, 0
    return draw()
  end
  local id
  id = index.request('query', {
    text = text,
    limit = result_limit,
    ignored = s.include_ignored,
    kind = 'file',
  }, function(response)
    -- Answers to superseded keystrokes are dropped.
    if session ~= s or s.latest_request ~= id then
      return
    end
    s.items, s.total, s.selected = response.items or {}, response.total or 0, 1
    draw()
  end)
  s.latest_request = id
end

---@param restore_view boolean put the tree cursor back where it was
local function finish(restore_view)
  local s = session
  if not s then
    return
  end
  hide_panel()
  session = nil
  vim.cmd.stopinsert()
  if api.nvim_win_is_valid(s.tree_win) then
    vim.wo[s.tree_win][0].scrolloff = -1 -- back to the global setting
  end
  if api.nvim_win_is_valid(s.input_win) then
    api.nvim_win_close(s.input_win, true)
  end
  if api.nvim_buf_is_valid(s.input_buf) then
    api.nvim_buf_delete(s.input_buf, { force = true })
  end
  tree.state.showing = 'tree'
  tree.render()
  if api.nvim_win_is_valid(s.tree_win) then
    api.nvim_set_current_win(s.tree_win)
    if restore_view then
      vim.fn.winrestview(s.view)
    end
  end
end

local function move(delta)
  local s = assert(session)
  if #s.items == 0 then
    return
  end
  s.selected = (s.selected - 1 + delta) % #s.items + 1
  api.nvim_win_set_cursor(s.tree_win, { s.selected + 1, 0 })
  draw_panel()
end

local function accept()
  local s = assert(session)
  local item = s.items[s.selected]
  finish(item == nil)
  if item then
    local path = tree.absolute(item.path)
    tree.open_file(path)
    tree.reveal(path, false)
  end
end

--- Open the jump filter in the sidebar.
function M.start()
  local tree_win = tree.win()
  if session or not tree_win then
    return
  end
  if not index.running() then
    vim.notify(
      'sidetree: the jump filter needs the index program. Run :checkhealth sidetree.',
      vim.log.levels.WARN
    )
    return
  end
  api.nvim_set_current_win(tree_win)
  local view = vim.fn.winsaveview()

  local input_buf = api.nvim_create_buf(false, true)
  vim.bo[input_buf].buftype = 'nofile'
  vim.bo[input_buf].bufhidden = 'wipe'
  vim.bo[input_buf].filetype = 'sidetree_jump'
  vim.b[input_buf].completion = false -- completion plugins would cover the results
  tree.state.showing = 'jump'
  local input_win = api.nvim_open_win(input_buf, true, {
    relative = 'win',
    win = tree_win,
    row = 0,
    col = 0,
    width = api.nvim_win_get_width(tree_win),
    height = 1,
    style = 'minimal',
    border = 'none', -- overrides a global 'winborder'
    zindex = 60,
  })
  vim.wo[input_win].winhighlight = 'NormalFloat:Normal'
  session = {
    input_buf = input_buf,
    input_win = input_win,
    tree_win = tree_win,
    view = view,
    items = {},
    total = 0,
    selected = 1,
    latest_request = 0,
    include_ignored = config.options.jump_includes_ignored,
  }
  draw()

  api.nvim_create_autocmd(
    { 'TextChangedI', 'TextChanged' },
    { buffer = input_buf, callback = query }
  )
  api.nvim_create_autocmd('WinLeave', {
    buffer = input_buf,
    once = true,
    callback = function()
      vim.schedule(function()
        finish(true)
      end)
    end,
  })

  local function map(keys, action)
    for _, key in ipairs(keys) do
      vim.keymap.set({ 'i', 'n' }, key, action, { buffer = input_buf, nowait = true })
    end
  end
  map({ '<CR>' }, accept)
  map({ '<C-c>' }, function()
    finish(true)
  end)
  vim.keymap.set('i', '<Esc>', function()
    finish(true)
  end, { buffer = input_buf, nowait = true })
  vim.keymap.set('n', '<Esc>', function()
    finish(true)
  end, { buffer = input_buf, nowait = true })
  map({ '<C-n>', '<Down>', '<C-j>' }, function()
    move(1)
  end)
  map({ '<C-p>', '<Up>', '<C-k>' }, function()
    move(-1)
  end)
  map({ '<C-g>' }, function()
    local s = assert(session)
    s.include_ignored = not s.include_ignored
    query()
    draw()
  end)

  vim.cmd.startinsert()
end

return M
