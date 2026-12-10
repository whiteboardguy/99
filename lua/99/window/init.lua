--- TODO: I need to refactor a lot of this file
--- it really sucks
local Agents = require("99.extensions.agents")
local Point = require("99.geo").Point

local BASE = 100
local LEGEND = 200

--- @class _99.window.Module
--- @field active_windows _99.window.Window[]
local M = {
  active_windows = {},
}

local nsid = vim.api.nvim_create_namespace("99.window.error")
local legend_nsid = vim.api.nvim_create_namespace("99.window.legend")
local win_valid = vim.api.nvim_win_is_valid
local buf_valid = vim.api.nvim_buf_is_valid

--- @class _99.window.Config
--- @field width number
--- @field height number
--- @field row number?
--- @field col number?
--- @field anchor string?
--- @field border nil | string | string[]
--- @field zindex number?
--- @field relative string?
--- @field focusable boolean?
--- @field title string?

--- @class _99.window.Window
--- @field config _99.window.Config
--- @field win_id number
--- @field buf_id number
--- @field type "capture_input" | "status" | "legend" | "ephemeral" | nil
--- @field legend _99.window.Window?
--- @field finish? fun(success: boolean, result: string): nil

--- @class _99.window.SplitWindow
--- @field win number
--- @field buffer number

--- @param lines string[]
--- @return string[]
local function ensure_no_new_lines(lines)
  local display_lines = {}
  for _, line in ipairs(lines) do
    local split_lines = vim.split(line, "\n")
    for _, clean_line in ipairs(split_lines) do
      table.insert(display_lines, clean_line)
    end
  end
  return display_lines
end

--- @return number
--- @return number
local function get_ui_dimensions()
  local ui = vim.api.nvim_list_uis()[1]
  return ui.width, ui.height
end

--- @param zindex number
--- @return _99.window.Config
local function create_transparent_top_right_config(zindex)
  local width, _ = get_ui_dimensions()
  return {
    width = math.floor(width / 3),
    height = 1,
    col = width,
    anchor = "NE",
    border = nil,
    focusable = false,
    zindex = zindex,
  }
end

--- @return _99.window.Config
local function create_window_full_screen()
  local width, height = get_ui_dimensions()
  return {
    width = width - 2,
    height = height - 2,
    anchor = "NE",
    border = "rounded",
  }
end

--- @param win _99.window.Window
---@param offset_bottom number | nil
--- @return _99.window.Config
---@diagnostic disable-next-line
local function create_window_inside(win, offset_bottom)
  local config = win.config
  offset_bottom = offset_bottom or 0
  return {
    width = config.width - 2,
    height = 1,
    row = config.row + config.height - offset_bottom,
    col = config.col + 1,
    anchor = config.anchor,
  }
end

--- @return _99.window.Config
local function create_centered_window()
  local width, height = get_ui_dimensions()
  local win_width = math.floor(width / 2)
  local win_height = math.max(6, math.min(math.floor(height / 3), 12))
  return {
    width = win_width,
    height = win_height,
    row = math.floor((height - win_height) / 2),
    col = math.floor((width - win_width) / 2),
    border = "rounded",
  }
end

--- @param config _99.window.Config
--- @param title string?
local function full_config(config, title)
  local out = {
    relative = config.relative or "editor",
    width = config.width,
    height = config.height,
    row = config.row or 0,
    col = config.col or 0,
    anchor = config.anchor,
    style = "minimal",
    border = config.border,
    zindex = config.zindex or 1,
    focusable = config.focusable ~= false,
  }
  local window_title = title or config.title
  if window_title ~= nil and window_title ~= "" then
    out.title = window_title
    out.title_pos = "center"
  end
  return out
end

--- @param config _99.window.Config
--- @param title string
--- @param enter boolean
--- @param win_type _99.window.Window["type"]?
--- @return _99.window.Window
local function create_floating_window(config, title, enter, win_type)
  local buf_id = vim.api.nvim_create_buf(false, true)
  local win_id =
    vim.api.nvim_open_win(buf_id, enter, full_config(config, title))
  local window = {
    config = config,
    win_id = win_id,
    buf_id = buf_id,
    type = win_type,
  }
  vim.wo[win_id].wrap = true

  table.insert(M.active_windows, window)
  return window
end

--- @param window _99.window.Window
local function highlight_error(window)
  local line_count = vim.api.nvim_buf_line_count(window.buf_id)
  if line_count > 0 then
    vim.api.nvim_buf_set_extmark(window.buf_id, nsid, 0, 0, {
      end_row = line_count,
      hl_group = "ErrorMsg",
      hl_eol = true,
    })
  end
end

--- Compact error surface: title plus the message, no banner copy.  Reserve
--- it for fatal or explicitly requested cases; failures normally go through
--- vim.notify (see 99.ops.error).
---
--- @param error_text string
--- @return _99.window.Window
function M.display_error(error_text)
  M.close_by_types({ "ephemeral" })
  local config = create_centered_window()
  config.height = math.min(config.height, 10)
  local window = create_floating_window(config, " 99 ", true, "ephemeral")
  local lines = ensure_no_new_lines(vim.split(error_text, "\n"))

  vim.api.nvim_buf_set_lines(window.buf_id, 0, -1, false, lines)
  highlight_error(window)
  return window
end

--- @param window _99.window.Window
local function window_close(window)
  if win_valid(window.win_id) then
    vim.api.nvim_win_close(window.win_id, true)
  end
  if buf_valid(window.buf_id) then
    vim.api.nvim_buf_delete(window.buf_id, { force = true })
  end
end

--- @param window _99.window.Window
--- @return boolean
function M.valid(window)
  if window == nil then
    return false
  end
  return win_valid(window.win_id) and buf_valid(window.buf_id)
end

--- Close only windows whose type is listed.  Stale (invalid) entries of
--- those types are pruned too.  This is the typed replacement for the old
--- global clear which let status strip kill capture input and vice versa.
--- @param types string[]
function M.close_by_types(types)
  local wanted = {}
  for _, t in ipairs(types) do
    wanted[t] = true
  end
  for i = #M.active_windows, 1, -1 do
    local window = M.active_windows[i]
    if wanted[window.type] then
      --- remove before close: closing re-enters via WinClosed/finish,
      --- which mutates active_windows; removing after would delete
      --- a different entry and leave a zombie untracked window
      table.remove(M.active_windows, i)
      window_close(window)
    end
  end
end

--- listeners notified when capture input opens/closes (status strip sync)
--- @type fun(): nil[]
local capture_listeners = {}

local function notify_capture_listeners()
  local copy = {}
  for i, fn in ipairs(capture_listeners) do
    copy[i] = fn
  end
  for _, fn in ipairs(copy) do
    pcall(fn)
  end
end

--- @param fn fun(): nil
--- @return fun(): nil unsubscribe
function M.add_capture_listener(fn)
  table.insert(capture_listeners, fn)
  local active = true
  return function()
    if not active then
      return
    end
    active = false
    for i, existing in ipairs(capture_listeners) do
      if existing == fn then
        table.remove(capture_listeners, i)
        break
      end
    end
  end
end

--- TODO: i dont like how the other interfaces have text being passed in
--- but this one is lines.  probably need to revisit this
--- @param lines string[]
function M.display_full_screen_message(lines)
  --- TODO: i really dislike that i am closing and opening windows
  --- i think it would be better to preserve the one that is already open
  --- but i just want this to work and then later... ohh much later, ill fix
  --- this basic nonsense
  M.close_by_types({ "ephemeral" })
  local window = create_floating_window(
    create_window_full_screen(),
    " 99 ",
    true,
    "ephemeral"
  )
  local display_lines = ensure_no_new_lines(lines)
  vim.api.nvim_buf_set_lines(window.buf_id, 0, -1, false, display_lines)
end

--- @return _99.window.Window
--- @return _99.window.Config
function M.create_centered_window()
  M.close_by_types({ "ephemeral" })
  local config = create_centered_window()
  local window = create_floating_window(config, " 99 ", true, "ephemeral")
  return window, config
end

--- @param message string[]
function M.display_centered_message(message)
  M.close_by_types({ "ephemeral" })
  local config = create_centered_window()
  local window = create_floating_window(config, " 99 ", true, "ephemeral")
  local display_lines = ensure_no_new_lines(message)

  vim.api.nvim_buf_set_lines(window.buf_id, 0, -1, false, display_lines)

  return window
end

--- @param win _99.window.Window
--- @param name string
local function set_default_win_options(win, name)
  vim.api.nvim_buf_set_name(win.buf_id, name)
  vim.wo[win.win_id].number = true
  vim.bo[win.buf_id].filetype = "99"
  vim.bo[win.buf_id].buftype = "acwrite"
  vim.bo[win.buf_id].bufhidden = "wipe"
  vim.bo[win.buf_id].swapfile = false
end

--- @param win _99.window.Window
--- @param rules _99.Agents.Rules?
--- @param group any
local function highlight_rules_found(win, rules, group)
  if rules == nil then
    return
  end

  local rule_nsid = vim.api.nvim_create_namespace("99.window.rules")
  local function check_and_highlight_rules()
    if not win_valid(win.win_id) then
      return
    end

    vim.api.nvim_buf_clear_namespace(win.buf_id, rule_nsid, 0, -1)

    local lines = vim.api.nvim_buf_get_lines(win.buf_id, 0, -1, false)
    local buffer_text = table.concat(lines, "\n")
    if not buffer_text:find("#", 1, true) then
      return
    end
    local rules_and_names = Agents.by_name(rules, buffer_text)
    local found_rules = rules_and_names.rules
    if not found_rules or vim.tbl_isempty(found_rules) then
      return
    end

    local rule_names = rules_and_names.names
    for line_num, line in ipairs(lines) do
      for _, rule_name in ipairs(rule_names) do
        local start_col = 0
        while true do
          local found_start, found_end =
            string.find(line, rule_name, start_col + 1, true)
          if not found_start then
            break
          end

          -- Highlight the matched rule
          vim.api.nvim_buf_set_extmark(
            win.buf_id,
            rule_nsid,
            line_num - 1,
            found_start - 1,
            {
              end_col = found_end,
              hl_group = "Search",
            }
          )

          start_col = found_end --[[ @as number ]]
        end
      end
    end
  end

  --- debounce the per-keystroke highlight pass (full buffer scan + extmarks)
  local highlight_timer = vim.uv.new_timer()
  local function schedule_highlight()
    highlight_timer:stop()
    highlight_timer:start(
      100,
      0,
      vim.schedule_wrap(function()
        check_and_highlight_rules()
      end)
    )
  end

  vim.api.nvim_create_autocmd("InsertLeave", {
    group = group,
    buffer = win.buf_id,
    callback = function()
      highlight_timer:stop()
      check_and_highlight_rules()
    end,
  })

  vim.api.nvim_create_autocmd({ "TextChanged", "TextChangedI" }, {
    group = group,
    buffer = win.buf_id,
    callback = function()
      schedule_highlight()
    end,
  })

  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = win.buf_id,
    callback = function()
      highlight_timer:stop()
      pcall(function()
        highlight_timer:close()
      end)
    end,
  })
end

--- @alias _99.window.KeyMap table<string, string>
--- @class _99.window.CaptureInputOpts
--- @field cb fun(success: boolean, result: string): nil
--- @field on_load? fun(): nil
--- @field on_close? fun(): nil
--- @field content? string[]
--- @field rules? _99.Agents.Rules
--- @field keymap? _99.window.KeyMap

--- @param keymap _99.window.KeyMap
--- @param width number
--- @return string[]
local function keymap_lines(keymap, width)
  local keys = vim.tbl_keys(keymap)
  table.sort(keys)

  local lines = { "" }
  for _, key in ipairs(keys) do
    local current = lines[#lines]
    local legend = string.format("%s=%s", key, keymap[key])
    if #current + #legend + 1 > width then
      table.insert(lines, legend)
    else
      lines[#lines] = string.format("%s %s", current, legend)
    end
  end

  return lines
end

--- @param win _99.window.Window
--- @param keymap _99.window.KeyMap
local function create_window_legend(win, keymap)
  local lines = keymap_lines(keymap, win.config.width - 2)
  local keyoffset = #lines
  local keymap_config = create_window_inside(win, keyoffset - 1)
  keymap_config.height = keyoffset
  keymap_config.zindex = LEGEND

  local keymap_win = create_floating_window(keymap_config, "", false, "legend")
  vim.bo[keymap_win.buf_id].buftype = "nofile"
  vim.bo[keymap_win.buf_id].bufhidden = "wipe"
  vim.bo[keymap_win.buf_id].swapfile = false
  vim.bo[keymap_win.buf_id].modifiable = true
  vim.bo[keymap_win.buf_id].readonly = false
  vim.api.nvim_buf_set_lines(keymap_win.buf_id, 0, -1, false, lines)

  vim.api.nvim_buf_clear_namespace(keymap_win.buf_id, legend_nsid, 0, -1)
  for line_num, line in ipairs(lines) do
    local start_col = 1
    while true do
      local found_start, found_end = string.find(line, "%S+=%S+", start_col)
      if not found_start then
        break
      end

      local legend = string.sub(line, found_start, found_end)
      local separator = string.find(legend, "=", 1, true)
      if separator and separator > 1 and separator < #legend then
        local key_start = found_start - 1
        local key_end = found_start + separator - 2
        local value_start = found_start + separator - 1

        vim.api.nvim_buf_set_extmark(
          keymap_win.buf_id,
          legend_nsid,
          line_num - 1,
          key_start,
          {
            end_col = key_end,
            hl_group = "WarningMsg",
          }
        )

        vim.api.nvim_buf_set_extmark(
          keymap_win.buf_id,
          legend_nsid,
          line_num - 1,
          value_start,
          {
            end_col = found_end,
            hl_group = "Comment",
          }
        )
      end

      start_col = found_end + 1
    end
  end

  vim.bo[keymap_win.buf_id].modifiable = false
  vim.bo[keymap_win.buf_id].readonly = true

  -- one for the border, one for the extra space, and then keymap count
  vim.wo[win.win_id].scrolloff = keyoffset + 2
  return keymap_win
end

--- @param name string
--- @param opts _99.window.CaptureInputOpts
function M.capture_input(name, opts)
  M.close_by_types({ "capture_input", "legend", "ephemeral" })

  local config = create_centered_window()
  local win = create_floating_window(
    config,
    string.format(" 99 %s ", name),
    true,
    "capture_input"
  )

  set_default_win_options(win, "99-prompt")
  vim.api.nvim_set_current_win(win.win_id)

  opts.keymap = opts.keymap or {}
  opts.keymap.q = "cancel"
  win.legend = create_window_legend(win, opts.keymap)

  local group = vim.api.nvim_create_augroup(
    "99_present_prompt_" .. win.buf_id,
    { clear = true }
  )

  local finished = false
  --- single close path for q / :w / WinClosed / BufUnload.  finished flag
  --- set first: closing windows re-enters BufUnload/WinClosed synchronously.
  --- @param success boolean
  --- @param result string
  local function finish(success, result)
    if finished then
      return
    end
    finished = true

    if win.legend ~= nil then
      M.close(win.legend)
      win.legend = nil
    end
    M.close(win)
    pcall(vim.api.nvim_del_augroup_by_id, group)

    notify_capture_listeners()
    if opts.on_close then
      pcall(opts.on_close)
    end
    opts.cb(success, result)
  end
  win.finish = finish

  highlight_rules_found(win, opts.rules, group)
  vim.api.nvim_create_autocmd("BufLeave", {
    group = group,
    buffer = win.buf_id,
    callback = function()
      if finished then
        return
      end
      if win_valid(win.win_id) then
        vim.api.nvim_set_current_win(win.win_id)
      else
        finish(false, "")
      end
    end,
  })

  vim.api.nvim_create_autocmd("BufWriteCmd", {
    group = group,
    buffer = win.buf_id,
    callback = function()
      if finished or not buf_valid(win.buf_id) then
        return
      end
      local lines = vim.api.nvim_buf_get_lines(win.buf_id, 0, -1, false)
      local result = table.concat(lines, "\n")
      finish(true, result)
    end,
  })

  vim.api.nvim_create_autocmd("BufUnload", {
    group = group,
    buffer = win.buf_id,
    callback = function()
      finish(false, "")
    end,
  })

  vim.api.nvim_create_autocmd("WinClosed", {
    group = group,
    pattern = tostring(win.win_id),
    callback = function()
      finish(false, "")
    end,
  })

  vim.keymap.set("n", "q", function()
    finish(false, "")
  end, { buffer = win.buf_id, nowait = true })

  if opts.on_load then
    vim.schedule(opts.on_load)
  end

  if opts.content then
    vim.api.nvim_buf_set_lines(
      win.buf_id,
      0,
      -1,
      false,
      ensure_no_new_lines(opts.content)
    )
  end

  notify_capture_listeners()
  return win
end

--- @param name string
--- @param opts _99.window.CaptureInputOpts
function M.capture_select_input(name, opts)
  local win
  win = M.capture_input(name, {
    content = opts.content,
    rules = opts.rules,
    keymap = opts.keymap,
    on_close = opts.on_close,
    cb = function(success, result)
      opts.cb(success, result)
    end,
    on_load = function()
      vim.bo[win.buf_id].modifiable = false
      vim.bo[win.buf_id].readonly = true
      if opts.on_load then
        opts.on_load()
      end
    end,
  })

  vim.keymap.set("n", "<CR>", function()
    if not win_valid(win.win_id) then
      return
    end

    local point = Point:from_cursor()
    local line = point:line(win.buf_id)
    if win.finish then
      win.finish(true, line or "")
    end
  end, { buffer = win.buf_id, nowait = true })
end

function M.clear_active_popups()
  local windows = M.active_windows
  M.active_windows = {}
  for _, window in ipairs(windows) do
    window_close(window)
  end
end

--- Single-line, borderless status strip in the top right.  The caller feeds
--- the text through set_status_text.
---
--- @return _99.window.Window
function M.status_window()
  M.close_by_types({ "status" })
  local config = create_transparent_top_right_config(100)
  local window = create_floating_window(config, nil, false, "status")
  return window
end

--- Resize only when the geometry actually changed; both dimensions matter
--- (the old height-only guard ignored width updates).
---
--- @param win _99.window.Window
--- @param width number
--- @param height number
function M.resize(win, width, height)
  assert(M.is_active_window(win), "you cannot pass in an inactive window")
  if win.config.height == height and win.config.width == width then
    return
  end
  win.config.height = height
  win.config.width = width
  vim.api.nvim_win_set_config(win.win_id, full_config(win.config))
end

--- Replace the status strip content, sizing the window to the text (capped
--- at a third of the screen).
---
--- @param win _99.window.Window
--- @param text string
function M.set_status_text(win, text)
  if not M.valid(win) then
    return
  end
  local ui_width = get_ui_dimensions()
  local width = math.max(12, vim.fn.strdisplaywidth(text) + 2)
  width = math.min(width, math.floor(ui_width / 3))
  M.resize(win, width, 1)
  vim.api.nvim_buf_set_lines(win.buf_id, 0, -1, false, { text })
end

--- @return boolean
function M.has_windows()
  return #M.active_windows > 0
end

--- @return boolean
function M.has_capture_window()
  for _, w in ipairs(M.active_windows) do
    if
      w.type == "capture_input"
      and win_valid(w.win_id)
      and buf_valid(w.buf_id)
    then
      return true
    end
  end
  return false
end

function M.refresh_active_windows()
  --- @type _99.window.Window[]
  local actives = {}
  for _, w in ipairs(M.active_windows) do
    if M.valid(w) then
      table.insert(actives, w)
    end
  end
  M.active_windows = actives
end

--- @param win _99.window.Window
--- @return boolean
function M.is_active_window(win)
  if win == nil then
    return false
  end
  for _, active_win in ipairs(M.active_windows) do
    if active_win.win_id == win.win_id then
      return true
    end
  end
  return false
end

--- @param win _99.window.Window
function M.close(win)
  if win == nil then
    return
  end
  for i, active_win in ipairs(M.active_windows) do
    if active_win.win_id == win.win_id then
      table.remove(M.active_windows, i)
      break
    end
  end
  if M.valid(win) then
    window_close(win)
  end
end

--- @class _99.window.SplitWindowOpts
--- @field split_direction "vertical" | "horizontal"
--- @field window_opts table<string, any>
--- @field filetype string | nil

--- @param content string[]
---@param buffer number | nil
---@param opts _99.window.SplitWindowOpts | nil
--- @return _99.window.SplitWindow
function M.create_split(content, buffer, opts)
  opts = opts or { split_direction = "vertical" }
  opts.window_opts = opts.window_opts or {}
  opts.split_direction = opts.split_direction or "vertical"
  opts.filetype = opts.filetype or "markdown"

  local split_direction = opts.split_direction
  assert(
    split_direction == "vertical" or split_direction == "horizontal",
    "unknown split direction: "
      .. vim.inspect(split_direction)
      .. " : must be horizontal or vertical"
  )

  if split_direction == "horizontal" then
    vim.cmd("split")
  else
    vim.cmd("vsplit")
  end

  local win_id = vim.api.nvim_get_current_win()
  local buf_id = buffer
  if not buf_id or not buf_valid(buf_id) then
    buf_id = vim.api.nvim_create_buf(false, false)
    vim.api.nvim_buf_set_lines(
      buf_id,
      0,
      -1,
      false,
      ensure_no_new_lines(content)
    )
  end

  vim.api.nvim_win_set_buf(win_id, buf_id)
  vim.bo[buf_id].filetype = opts.filetype
  for option, value in pairs(opts.window_opts) do
    vim.wo[win_id][option] = value
  end
  return {
    win = win_id,
    buffer = buf_id,
  }
end
return M
