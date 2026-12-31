--- Builds the index program. Meant for a plugin manager's build step.
local M = {}

---@param plugin_dir string root of this plugin
function M.run(plugin_dir)
  local home_blood = vim.fn.expand '~/.blood/bin/blood'
  local blood = vim.fn.executable 'blood' == 1 and 'blood'
    or (vim.fn.executable(home_blood) == 1 and home_blood)
  if not blood then
    error(
      'sidetree: the Blood compiler was not found on PATH or in ~/.blood/bin. '
        .. 'Install it from https://blood-lang.org, then rebuild this plugin.'
    )
  end
  local result = vim
    .system(
      { blood, 'build', '--release', '-o', 'sidetree-index' },
      { cwd = plugin_dir .. '/index', text = true }
    )
    :wait()
  if result.code ~= 0 then
    error(
      'sidetree: building the index program failed:\n'
        .. (result.stderr or '')
        .. (result.stdout or '')
    )
  end
end

return M
