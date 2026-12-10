local M = {}

--- @param str string
---@param word_count number
---@return string[]
function M.split_with_count(str, word_count)
  local out = {}
  local words = vim.split(str, "%s+", { trimempty = true })

  local count = math.min(word_count, #words)
  for i = 1, count do
    table.insert(out, words[i])
  end

  return out
end

function M.copy(t)
  assert(type(t) == "table", "passed in non table into table")
  local out = {}
  for k, v in pairs(t) do
    out[k] = v
  end
  for i, v in ipairs(t) do
    out[i] = v
  end
  return out
end

--- @param dir string
--- @return string
function M.random_file(dir)
  --- hrtime is monotonic and unique per nvim instance, so concurrent
  --- requests can never collide (the old math.random * 10000 space could)
  return string.format("%s/99-%d", dir, vim.uv.hrtime())
end

--- @param dir string
--- @param name string
--- @return string
function M.named_tmp_file(dir, name)
  return string.format("%s/99-%s", dir, name)
end

--- @param path string
--- @return table | nil
function M.read_file_json_safe(path)
  local ok, fh = pcall(io.open, path, "r")
  if ok and fh then
    local ok2, content = pcall(fh.read, fh, "*a")
    pcall(fh.close, fh)
    if not ok2 then
      return nil
    end
    local ok3, obj = pcall(vim.json.decode, content)
    if ok3 and obj then
      return obj
    end
  end
end

--- Wrap a function so it only ever runs once.  Later calls are no-ops.
---
--- @generic T
--- @param fn T
--- @return T
function M.once(fn)
  local called = false
  return function(...)
    if called then
      return
    end
    called = true
    return fn(...)
  end
end

--- Decode one JSON line, returning nil instead of raising on bad input.
---
--- @param line string
--- @return table | nil
function M.decode_json_line(line)
  if type(line) ~= "string" or vim.trim(line) == "" then
    return nil
  end
  local ok, obj = pcall(vim.json.decode, line)
  if not ok or type(obj) ~= "table" then
    return nil
  end
  return obj
end

--- @param text string
--- @return string
function M.one_line(text)
  return vim.trim(text:gsub("[\r\n]+", " "))
end

--- @param text string
--- @param max number
--- @return string
function M.truncate(text, max)
  if #text <= max then
    return text
  end
  return text:sub(1, max) .. " …"
end

--- Provider command builders place the user prompt as the final positional
--- arg.  Injecting extra CLI args before that preserves flag parsing.
---
--- @param command string[]
--- @param extra_args string[]
--- @return string[]
function M.add_args_before_prompt(command, extra_args)
  if not extra_args or #extra_args == 0 then
    return command
  end
  local prompt = table.remove(command)
  vim.list_extend(command, extra_args)
  table.insert(command, prompt)
  return command
end

--- @param obj table
---@param path string
function M.write_file_json_safe(obj, path)
  local ok, fh = pcall(io.open, path, "w")
  if not ok or not fh then
    return
  end

  local obj_str
  local enc_ok, enc_result = pcall(vim.json.encode, obj)
  if not enc_ok then
    pcall(fh.close, fh)
    return
  end
  obj_str = enc_result

  pcall(fh.write, fh, obj_str)
  pcall(fh.close, fh)
end

return M
