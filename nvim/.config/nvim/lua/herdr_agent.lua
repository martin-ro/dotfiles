local M = {}

local config = {
  include_body = false,
  same_workspace_only = false,
  auto_send_single = false,
}

local function hc(args)
  local result = vim.system(vim.list_extend({ "hc" }, args), { text = true }):wait()
  if result.code ~= 0 then
    return nil, (result.stderr ~= "" and result.stderr or result.stdout)
  end
  return result.stdout
end

local function hc_json(args)
  local out, err = hc(args)
  if not out then
    return nil, err
  end
  local ok, decoded = pcall(vim.json.decode, out, { luanil = { object = true, array = true } })
  if not ok or type(decoded) ~= "table" then
    return nil, "could not parse 'hc " .. args[1] .. "' output"
  end
  return decoded
end

-- Agents are Herdr terminals with a status (idle, working, done, ...).
-- Shells, lazygit and nvim have none.
local function candidate_panes()
  local me = vim.env.HC_TERMINAL_ID
  local info = me and hc_json({ "get", me, "--json" }) or {}
  local labels = info.labels or {}

  local here = {}
  if labels["herdr.space"] then
    local res = hc_json({ "ls", "--json", "--label", "herdr.space=" .. labels["herdr.space"] })
    for _, t in ipairs(res and res.terminals or {}) do
      here[t.address] = true
    end
  end

  local res, err = hc_json({ "ls", "--json" })
  if not res then
    return nil, err
  end

  local candidates = {}
  for _, t in ipairs(res.terminals or {}) do
    local in_scope = not config.same_workspace_only or here[t.address]
    if t.status and t.address ~= me and in_scope then
      t.display = string.format("%s  [%s · %s]  %s", t.name or t.address, t.agent or "?", t.status, t.where or "")
      table.insert(candidates, t)
    end
  end

  table.sort(candidates, function(a, b)
    local ah, bh = here[a.address] or false, here[b.address] or false
    if ah ~= bh then
      return ah
    end
    local ai = a.status == "idle" or a.status == "done"
    local bi = b.status == "idle" or b.status == "done"
    if ai ~= bi then
      return ai
    end
    local at, bt = a.where == labels.where, b.where == labels.where
    if at ~= bt then
      return at
    end
    return a.address < b.address
  end)

  return candidates
end

local function dispatch(ref, body)
  vim.ui.input({ prompt = "note → " }, function(note)
    if note == nil then
      return
    end

    local payload = ref
    if note ~= "" then
      payload = payload .. " " .. note
    end
    if config.include_body and body and body ~= "" then
      payload = payload .. "\n\n" .. body
    end

    local candidates, err = candidate_panes()
    if not candidates then
      vim.notify("herdr-agent: " .. err, vim.log.levels.ERROR)
      return
    end
    if #candidates == 0 then
      vim.notify("herdr-agent: no other agent panes found", vim.log.levels.WARN)
      return
    end

    local function deliver(t)
      local _, send_err = hc({ "send", t.address, payload })
      if send_err then
        vim.notify("herdr-agent: send failed: " .. send_err, vim.log.levels.ERROR)
      else
        vim.notify("herdr-agent: sent " .. ref .. " → " .. t.display)
      end
    end

    if config.auto_send_single and #candidates == 1 then
      deliver(candidates[1])
      return
    end

    vim.ui.select(candidates, {
      prompt = "discuss with →",
      format_item = function(t)
        return t.display
      end,
    }, function(choice)
      if choice then
        deliver(choice)
      end
    end)
  end)
end

local function relative_path()
  local path = vim.fn.expand("%:.")
  if path == "" then
    return nil
  end
  return path
end

function M.discuss()
  vim.cmd([[execute "normal! \<Esc>"]])
  local path = relative_path()
  if not path then
    vim.notify("herdr-agent: buffer has no file path", vim.log.levels.WARN)
    return
  end

  local start_line = vim.fn.line("'<")
  local end_line = vim.fn.line("'>")
  local loc = start_line == end_line
      and string.format(" (line %d)", start_line)
      or string.format(" (lines %d-%d)", start_line, end_line)
  local ref = "@" .. path .. loc

  local body
  if config.include_body then
    body = table.concat(vim.fn.getline(start_line, end_line), "\n")
  end

  dispatch(ref, body)
end

function M.discuss_here()
  local path = relative_path()
  if not path then
    vim.notify("herdr-agent: buffer has no file path", vim.log.levels.WARN)
    return
  end

  local line = vim.fn.line(".")
  local ref = string.format("@%s (line %d)", path, line)
  local body = config.include_body and vim.fn.getline(line) or nil
  dispatch(ref, body)
end

function M.setup(opts)
  config = vim.tbl_extend("force", config, opts or {})
end

return M
