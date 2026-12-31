if vim.g.loaded_sidetree then
  return
end
vim.g.loaded_sidetree = true

local subcommands = { 'toggle', 'open', 'close', 'reveal' }

vim.api.nvim_create_user_command('Sidetree', function(command)
  local name = command.args == '' and 'toggle' or command.args
  if not vim.tbl_contains(subcommands, name) then
    vim.notify('Sidetree: unknown subcommand "' .. name .. '"', vim.log.levels.ERROR)
    return
  end
  require('sidetree')[name]()
end, {
  nargs = '?',
  desc = 'File tree sidebar',
  complete = function(lead)
    return vim.tbl_filter(function(name)
      return name:sub(1, #lead) == lead
    end, subcommands)
  end,
})

vim.api.nvim_create_autocmd('VimLeavePre', {
  callback = function()
    if package.loaded['sidetree.index'] then
      require('sidetree.index').close()
    end
  end,
})
