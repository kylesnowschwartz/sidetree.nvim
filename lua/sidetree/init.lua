--- Public interface. Works without calling setup(); setup() only changes options.
local M = {}

local function tree()
  return require 'sidetree.tree'
end

---@param options? sidetree.Options
function M.setup(options)
  require('sidetree.config').merge(options)
end

function M.open()
  tree().open()
end

function M.close()
  tree().close()
end

function M.toggle()
  if tree().win() then
    tree().close()
  else
    tree().open()
  end
end

--- Open the sidebar with the cursor on a file (the current buffer's file by default).
---@param path? string
function M.reveal(path)
  path = path or vim.api.nvim_buf_get_name(0)
  local is_file = path ~= '' and vim.bo.buftype == ''
  tree().open()
  if is_file then
    tree().reveal(path)
  end
end

---@return sidetree.Node? node under the cursor in the sidebar
function M.current_node()
  return tree().node_at_cursor()
end

--- Built-in actions, usable from custom mappings. Each takes the node under the cursor.
---@type table<string, fun(node: sidetree.Node?)>
M.actions = {}

local function open_with(how)
  return function(node)
    if not node then
      return
    end
    if node.is_dir then
      tree().toggle_dir(node.rel)
    else
      tree().open_file(node.path, how)
    end
  end
end

M.actions.open = open_with 'edit'
M.actions.open_split = open_with 'split'
M.actions.open_vsplit = open_with 'vsplit'

function M.actions.close_dir()
  tree().close_dir()
end

function M.actions.jump()
  require('sidetree.jump').start()
end

function M.actions.refresh()
  tree().refresh()
end

function M.actions.close()
  tree().close()
end

function M.actions.toggle_ignored()
  local state = tree().state
  state.hide_ignored = not state.hide_ignored
  tree().render()
end

for _, name in ipairs { 'add', 'rename', 'move', 'copy', 'delete', 'paste' } do
  M.actions[name] = function(node)
    require('sidetree.fileops')[name](node)
  end
end

function M.actions.mark_copy(node)
  require('sidetree.fileops').mark(node, false)
end

function M.actions.mark_cut(node)
  require('sidetree.fileops').mark(node, true)
end

function M.actions.help()
  local lines = {}
  for key, mapping in pairs(require('sidetree.config').options.mappings) do
    if mapping then
      lines[#lines + 1] =
        string.format('%-16s %s', key, type(mapping) == 'string' and mapping or 'custom')
    end
  end
  table.sort(lines)
  vim.notify(table.concat(lines, '\n'), vim.log.levels.INFO, { title = 'sidetree keys' })
end

tree().on_new_buffer = function(buf)
  for key, mapping in pairs(require('sidetree.config').options.mappings) do
    local action = type(mapping) == 'string' and M.actions[mapping] or mapping
    if type(mapping) == 'string' and not action then
      vim.notify(
        'sidetree: unknown action "' .. mapping .. '" for key ' .. key,
        vim.log.levels.WARN
      )
    elseif action then
      vim.keymap.set('n', key, function()
        action(tree().node_at_cursor())
      end, {
        buffer = buf,
        nowait = true,
        desc = type(mapping) == 'string' and ('sidetree: ' .. mapping) or 'sidetree',
      })
    end
  end
end

return M
