--- Client for the index process (see docs/protocol.md).
--- Directory listing falls back to a plain Lua read when the process is not running, so
--- browsing keeps working if the executable is missing or has exited.
local M = {}

local uv = vim.uv

---@class sidetree.Item
---@field name string
---@field kind 'file'|'dir'|'link'
---@field target_kind? 'file'|'dir'
---@field ignored? boolean

local job ---@type integer?
local root ---@type string?
local next_id = 0
local pending = {} ---@type table<integer, fun(response: table)>
local listeners = {} ---@type table<string, fun(event: table)[]>
local partial_line = ''
local warned_missing = false

local function plugin_root()
  return vim.fs.dirname(vim.fs.dirname(vim.fs.dirname(debug.getinfo(1, 'S').source:sub(2))))
end

---@return string? executable
local function find_executable()
  local configured = require('sidetree.config').options.index_cmd
  if configured then
    return vim.fn.executable(configured) == 1 and configured or nil
  end
  local built = plugin_root() .. '/index/sidetree-index'
  if vim.fn.executable(built) == 1 then
    return built
  end
  return vim.fn.executable 'sidetree-index' == 1 and 'sidetree-index' or nil
end

local function handle_line(line)
  if line == '' then
    return
  end
  local ok, message = pcall(vim.json.decode, line)
  if not ok or type(message) ~= 'table' then
    return
  end
  if message.event then
    for _, listener in ipairs(listeners[message.event] or {}) do
      listener(message)
    end
  elseif message.id and pending[message.id] then
    local callback = pending[message.id]
    pending[message.id] = nil
    callback(message)
  end
end

local function on_stdout(_, data)
  -- jobstart splits on newlines; the first piece continues the last one of the previous call.
  data[1] = partial_line .. data[1]
  partial_line = table.remove(data)
  for _, line in ipairs(data) do
    handle_line(line)
  end
end

local function fail_pending(reason)
  local waiting = pending
  pending = {}
  for _, callback in pairs(waiting) do
    callback { error = reason }
  end
end

---@return boolean running
function M.running()
  return job ~= nil
end

--- Start the index process if needed and point it at `dir`.
---@param dir string absolute path
function M.open(dir)
  root = dir
  if not job then
    local executable = find_executable()
    if not executable then
      if not warned_missing then
        warned_missing = true
        vim.notify(
          'sidetree: index program not found, so the jump filter and git marks are off. '
            .. 'Run :checkhealth sidetree for the build command.',
          vim.log.levels.WARN
        )
      end
      return
    end
    partial_line = ''
    job = vim.fn.jobstart({ executable }, {
      on_stdout = on_stdout,
      on_exit = function()
        job = nil
        fail_pending 'index process exited'
      end,
    })
    if job <= 0 then
      job = nil
      return
    end
  end
  M.request('open', { root = dir }, function() end)
end

--- Send one request. The callback always runs, with `{ error = ... }` on failure.
---@param op string
---@param params table
---@param callback fun(response: table)
---@return integer id larger than the id of every earlier request
function M.request(op, params, callback)
  next_id = next_id + 1
  local id = next_id
  if not job then
    vim.schedule(function()
      callback { error = 'index process not running' }
    end)
    return id
  end
  params.id = id
  params.op = op
  pending[id] = callback
  vim.fn.chansend(job, vim.json.encode(params) .. '\n')
  return id
end

---@param event 'scan'|'changed'|'git'
---@param listener fun(event: table)
function M.on(event, listener)
  listeners[event] = listeners[event] or {}
  table.insert(listeners[event], listener)
end

---@param dir string absolute path
---@return sidetree.Item[]
local function list_with_lua(dir)
  local items = {}
  local handle = uv.fs_scandir(dir)
  while handle do
    local name, kind = uv.fs_scandir_next(handle)
    if not name then
      break
    end
    local item = { name = name, kind = kind == 'directory' and 'dir' or 'file' }
    if kind == 'link' then
      local stat = uv.fs_stat(dir .. '/' .. name)
      item.kind = 'link'
      item.target_kind = stat and stat.type == 'directory' and 'dir' or 'file'
    end
    items[#items + 1] = item
  end
  table.sort(items, function(a, b)
    local a_dir, b_dir = M.is_dir(a), M.is_dir(b)
    if a_dir ~= b_dir then
      return a_dir
    end
    return a.name:lower() < b.name:lower()
  end)
  return items
end

---@param item sidetree.Item
---@return boolean
function M.is_dir(item)
  return item.kind == 'dir' or item.target_kind == 'dir'
end

--- List one directory, relative to the root given to `open`.
---@param dir string relative path, '' for the root
---@param callback fun(items: sidetree.Item[])
function M.list(dir, callback)
  local absolute = dir == '' and root or (root .. '/' .. dir)
  if not job then
    return callback(list_with_lua(absolute))
  end
  M.request('list', { dir = dir }, function(response)
    callback(response.items or list_with_lua(absolute))
  end)
end

function M.close()
  if job then
    M.request('close', {}, function() end)
  end
end

return M
