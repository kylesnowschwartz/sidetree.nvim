local M = {}

---@class sidetree.Node
---@field path string absolute path
---@field rel string path relative to the tree root
---@field name string
---@field is_dir boolean

---@alias sidetree.Mapping string|false|fun(node: sidetree.Node?)

---@class sidetree.Options
---@field width integer
---@field side 'left'|'right'
---@field index_cmd? string path to the sidetree-index executable; found automatically when nil
---@field jump_includes_ignored boolean whether the jump filter starts with gitignored files included
---@field jump_place_panel boolean experimental: show where the selected result sits in the tree, at the bottom of the sidebar
---@field jump_colors_top_folder boolean experimental: colour each result's top-level folder, one stable colour per folder
---@field mappings table<string, sidetree.Mapping> key to action name, function, or false to unmap
M.options = {
  width = 36,
  side = 'left',
  index_cmd = nil,
  jump_includes_ignored = false,
  jump_place_panel = true,
  jump_colors_top_folder = true,
  mappings = {
    ['<CR>'] = 'open',
    ['<2-LeftMouse>'] = 'open',
    ['o'] = 'open',
    ['l'] = 'open',
    ['h'] = 'close_dir',
    ['s'] = 'open_vsplit',
    ['S'] = 'open_split',
    ['/'] = 'jump',
    ['a'] = 'add',
    ['r'] = 'rename',
    ['m'] = 'move',
    ['c'] = 'copy',
    ['d'] = 'delete',
    ['Y'] = 'mark_copy',
    ['x'] = 'mark_cut',
    ['p'] = 'paste',
    ['I'] = 'toggle_ignored',
    ['R'] = 'refresh',
    ['q'] = 'close',
    ['?'] = 'help',
  },
}

---@param options? table
function M.merge(options)
  M.options = vim.tbl_deep_extend('force', M.options, options or {})
end

return M
