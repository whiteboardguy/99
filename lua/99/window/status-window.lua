local Window = require("99.window")
local Consts = require("99.consts")
local Throbber = require("99.ops.throbber")

--- @alias _99.StatusWindow.State "init" | "running"

--- @class _99.StatusWindow.Opts
--- this is pure a class for testing.   helps controls timings
--- @docs include
--- @field throbber_opts _99.Throbber.Opts | nil
--- options for the throbber in the top left
--- @field in_flight_interval number | nil
--- retained for compat; status sync is event-driven now, no polling loop
--- @field enable boolean | nil
--- defaults to true

--- @param opts _99.StatusWindow.Opts | nil
--- @return _99.StatusWindow.Opts
local function default_opts(opts)
  opts = opts or {}
  opts.throbber_opts = opts.throbber_opts
    or {
      throb_time = Consts.throbber_throb_time,
      cooldown_time = Consts.throbber_cooldown_time,
      tick_time = Consts.throbber_tick_time,
    }
  opts.in_flight_interval = opts.in_flight_interval
    or Consts.show_in_flight_requests_loop_time
  opts.enable = opts.enable == nil and true or opts.enable
  return opts
end

--- @class _99.StatusWindow
--- @field opts _99.StatusWindow.Opts
--- @field state _99.StatusWindow.State
--- @field win _99.window.Window | nil
--- @field throbber _99.Throbber | nil
--- @field _99 _99.State
--- @field _unsub_tracking fun(): nil
--- @field _unsub_capture fun(): nil
local StatusWindow = {}
StatusWindow.__index = StatusWindow

--- @param _99 _99.State
--- @param opts _99.StatusWindow.Opts | nil
function StatusWindow.new(_99, opts)
  return setmetatable({
    opts = default_opts(opts),
    state = "init",
    _99 = _99,
  }, StatusWindow)
end

function StatusWindow:_shutdown()
  if self.throbber then
    self.throbber:stop()
  end

  local win = self.win
  if win ~= nil then
    Window.close(win)
  end
  self.win = nil
  self.throbber = nil
end

--- single line: spinner, active request count, and the operation names.
--- e.g. `⠋ 2 · search visual`
---
--- @param icon string
function StatusWindow:_render(icon)
  local count = self._99.tracking:active_count()
  if count == 0 then
    self:_shutdown()
    return
  end

  --- capture prompt owns screen; capture-close listener resyncs
  if Window.has_capture_window() then
    self:_shutdown()
    return
  end

  local win = self.win
  if win == nil or not Window.valid(win) then
    --- window closed externally: recreate window only, keep throbber chain
    local ok, new_win = pcall(Window.status_window)
    if not ok then
      return
    end
    self.win = new_win
    win = new_win
  end

  local operations = {}
  for _, context in ipairs(self._99.tracking:active()) do
    if context.state == "requesting" then
      table.insert(operations, context.operation)
    end
  end
  table.sort(operations)

  local text = icon .. " " .. tostring(count)
  if #operations > 0 then
    text = text .. " · " .. table.concat(operations, " ")
  end
  Window.set_status_text(win, text)
end

--- event-driven sync: tracking changes and capture open/close drive this.
--- no permanent polling loop.
function StatusWindow:_sync()
  if self.state ~= "running" then
    return
  end

  Window.refresh_active_windows()

  if self._99.tracking:active_count() == 0 then
    self:_shutdown()
    return
  end

  --- capture prompt owns screen regardless of stale/nil/valid self.win;
  --- capture-close listener resyncs and strip returns
  if Window.has_capture_window() then
    self:_shutdown()
    return
  end

  if self.win == nil or not Window.valid(self.win) then
    local ok, win = pcall(Window.status_window)
    if not ok then
      return
    end

    self.win = win
    if self.throbber == nil then
      self.throbber = Throbber.new(function(icon)
        self:_render(icon)
      end, self.opts.throbber_opts)
      self.throbber:start()
    end
  end
end

function StatusWindow:start()
  if not self.opts.enable then
    return
  end

  assert(
    self.state == "init",
    "you cannot start an inflight request if we are not in init state: "
      .. self.state
  )

  self.state = "running"
  self._unsub_tracking = self._99.tracking:on_change(function()
    self:_sync()
  end)
  self._unsub_capture = Window.add_capture_listener(function()
    self:_sync()
  end)
  self:_sync()
end

function StatusWindow:stop()
  if not self.opts.enable then
    return
  end
  assert(
    self.state == "running",
    "you cannot stop a running status window if its not running"
  )
  self.state = "init"
  if self._unsub_tracking then
    self._unsub_tracking()
    self._unsub_tracking = nil
  end
  if self._unsub_capture then
    self._unsub_capture()
    self._unsub_capture = nil
  end
  self:_shutdown()
end

return StatusWindow
