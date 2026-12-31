--- Creating, renaming, moving, copying and deleting files from the sidebar.
local M = {}

local uv = vim.uv
local tree = require 'sidetree.tree'

local function warn(message)
  vim.notify('sidetree: ' .. message, vim.log.levels.ERROR)
end

--- The directory an action at this node applies to: the node itself when it is a
--- directory, its parent otherwise, and the root when the cursor is on no node.
---@param node sidetree.Node?
---@return string rel
local function directory_of(node)
  if not node then
    return ''
  end
  return node.is_dir and node.rel or tree.parent(node.rel)
end

---@param rel string
---@return string rel with a trailing slash, or '' for the root
local function with_slash(rel)
  return rel == '' and '' or (rel .. '/')
end

--- Re-read every loaded directory (an operation can create parent directories anywhere),
--- then put the cursor on `path`.
---@param path? string absolute
local function refresh_and_reveal(path)
  tree.refresh(nil, function()
    if path then
      tree.reveal(path)
    end
  end)
end

--- Point open buffers at a path that was renamed or moved.
local function rename_buffers(old_path, new_path)
  --- Remove a leftover, never-loaded buffer entry for `path` (Neovim keeps one under the
  --- old name after a rename), so the name is free and stale entries do not pile up.
  local function drop_unloaded(path, except)
    local other = vim.fn.bufnr('^' .. vim.fn.escape(path, '\\^$.*[]~') .. '$')
    if other ~= -1 and other ~= except and not vim.api.nvim_buf_is_loaded(other) then
      pcall(vim.api.nvim_buf_delete, other, { force = true })
    end
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_is_valid(buf) and vim.api.nvim_buf_get_name(buf) or ''
    local suffix = name == old_path and ''
      or (name:sub(1, #old_path + 1) == old_path .. '/' and name:sub(#old_path + 1))
    if suffix and vim.api.nvim_buf_is_loaded(buf) then
      drop_unloaded(new_path .. suffix, buf)
      vim.api.nvim_buf_set_name(buf, new_path .. suffix)
      drop_unloaded(name, buf)
      -- Setting the name marks the buffer as not matching its file; a forced write clears
      -- that. A buffer with unsaved edits is left alone so the edits are not saved unasked.
      if
        vim.bo[buf].buftype == ''
        and vim.api.nvim_buf_is_loaded(buf)
        and not vim.bo[buf].modified
      then
        vim.api.nvim_buf_call(buf, function()
          vim.cmd 'silent! write!'
        end)
      end
    end
  end
end

---@param from string relative
---@param to string relative
---@return boolean ok
local function move_path(from, to)
  if from == to or to == '' then
    return false
  end
  local target = tree.absolute(to)
  if uv.fs_stat(target) then
    warn(to .. ' already exists')
    return false
  end
  vim.fn.mkdir(vim.fs.dirname(target), 'p')
  local ok, err = uv.fs_rename(tree.absolute(from), target)
  if not ok then
    warn(err)
    return false
  end
  rename_buffers(tree.absolute(from), target)
  refresh_and_reveal(target)
  return true
end

---@param from string relative
---@param to string relative
---@param done fun(ok: boolean)
local function copy_path(from, to, done)
  local source, target = tree.absolute(from), tree.absolute(to)
  if uv.fs_stat(target) then
    warn(to .. ' already exists')
    return done(false)
  end
  vim.fn.mkdir(vim.fs.dirname(target), 'p')
  vim.system({ 'cp', '-R', source, target }, {}, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        warn(vim.trim(result.stderr))
        return done(false)
      end
      refresh_and_reveal(target)
      done(true)
    end)
  end)
end

---@param node sidetree.Node?
function M.add(node)
  local dir = with_slash(directory_of(node))
  vim.ui.input(
    { prompt = 'New file (end with / for a directory): ', default = dir, completion = 'file' },
    function(rel)
      if not rel or rel == '' or rel == dir then
        return
      end
      local path = tree.absolute(rel:gsub('/$', ''))
      if uv.fs_stat(path) then
        return warn(rel .. ' already exists')
      end
      if rel:sub(-1) == '/' then
        vim.fn.mkdir(path, 'p')
      else
        vim.fn.mkdir(vim.fs.dirname(path), 'p')
        local fd, err = uv.fs_open(path, 'w', 420) -- 0644
        if not fd then
          return warn(err)
        end
        uv.fs_close(fd)
      end
      -- New parent directories may have appeared anywhere above the new entry.
      refresh_and_reveal(path)
    end
  )
end

---@param node sidetree.Node?
function M.rename(node)
  if not node then
    return
  end
  vim.ui.input({ prompt = 'Rename to: ', default = node.name }, function(name)
    if name and name ~= '' and not name:find '/' then
      move_path(node.rel, with_slash(tree.parent(node.rel)) .. name)
    end
  end)
end

---@param node sidetree.Node?
function M.move(node)
  if not node then
    return
  end
  vim.ui.input({ prompt = 'Move to: ', default = node.rel, completion = 'file' }, function(rel)
    if rel then
      move_path(node.rel, (rel:gsub('/$', '')))
    end
  end)
end

---@param node sidetree.Node?
function M.copy(node)
  if not node then
    return
  end
  vim.ui.input({ prompt = 'Copy to: ', default = node.rel, completion = 'file' }, function(rel)
    if rel and rel ~= '' and rel ~= node.rel then
      copy_path(node.rel, (rel:gsub('/$', '')), function() end)
    end
  end)
end

---@param node sidetree.Node?
function M.delete(node)
  if not node then
    return
  end
  -- The system trash keeps the entry recoverable; without it the delete is permanent.
  local trash = vim.fn.executable 'trash' == 1
  local question = (trash and 'Move to trash: ' or 'Delete permanently: ')
    .. node.rel
    .. (node.is_dir and '/' or '')
    .. '?'
  if vim.fn.confirm(question, '&Yes\n&No', 2) ~= 1 then
    return
  end
  local ok
  if trash then
    ok = vim.system({ 'trash', node.path }):wait().code == 0
  else
    ok = vim.fn.delete(node.path, 'rf') == 0
  end
  if not ok then
    return warn('could not delete ' .. node.rel)
  end
  for _, buf in ipairs(vim.api.nvim_list_bufs()) do
    local name = vim.api.nvim_buf_get_name(buf)
    if name == node.path or name:sub(1, #node.path + 1) == node.path .. '/' then
      pcall(vim.api.nvim_buf_delete, buf, { force = true })
    end
  end
  refresh_and_reveal(nil)
end

---@param node sidetree.Node?
---@param cut boolean
function M.mark(node, cut)
  if not node then
    return
  end
  local marked = tree.state.marked
  if marked and marked.rel == node.rel and marked.cut == cut then
    tree.state.marked = nil
  else
    tree.state.marked = { rel = node.rel, cut = cut }
  end
  tree.render()
end

--- Put the marked entry into the directory at the cursor.
---@param node sidetree.Node?
function M.paste(node)
  local marked = tree.state.marked
  if not marked then
    return vim.notify(
      'sidetree: nothing marked to paste (mark with Y to copy or x to cut)',
      vim.log.levels.INFO
    )
  end
  local to = with_slash(directory_of(node)) .. marked.rel:match '[^/]*$'
  if marked.cut then
    if move_path(marked.rel, to) then
      tree.state.marked = nil
      tree.render()
    end
  else
    copy_path(marked.rel, to, function() end)
  end
end

return M
