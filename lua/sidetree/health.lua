local M = {}

function M.check()
  local health = vim.health
  health.start 'sidetree'

  local plugin_root = vim.fn.fnamemodify(debug.getinfo(1, 'S').source:sub(2), ':p:h:h:h')
  local configured = require('sidetree.config').options.index_cmd
  local executable = configured or (plugin_root .. '/index/sidetree-index')
  if vim.fn.executable(executable) == 1 then
    health.ok('index program found: ' .. executable)
  else
    health.error('index program not found: ' .. executable, {
      'The jump filter, git marks and live updates need it. Browsing works without it.',
      'Build it with the Blood compiler (https://blood-lang.org):',
      'cd ' .. plugin_root .. '/index && blood build --release -o sidetree-index',
    })
  end

  if require('sidetree.index').running() then
    health.ok 'index program is running'
  else
    health.info 'index program is not running (it starts when the sidebar first opens)'
  end

  if pcall(require, 'nvim-web-devicons') then
    health.ok 'nvim-web-devicons found: file icons are shown'
  else
    health.info 'nvim-web-devicons not found: files are shown without icons'
  end
end

return M
