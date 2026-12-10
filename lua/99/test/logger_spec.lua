-- luacheck: globals describe it assert before_each after_each
---@diagnostic disable: undefined-field, duplicate-set-field
local Logger = require("99.logger.logger")
local Levels = require("99.logger.level")
local time = require("99.time")
local eq = assert.are.same

local now = 0
time.now = function()
  return now
end

--- @class _99.Test.Logger.RequestLogs
--- @field last_access number
--- @field logs table<string, any>

--- @param all_logs string[][]
--- @return _99.Test.Logger.RequestLogs
local function l(all_logs)
  local out = {}
  for _, logs in ipairs(all_logs) do
    local lines = {}
    table.insert(out, lines)
    for _, log_line in ipairs(logs) do
      table.insert(lines, vim.json.decode(log_line))
    end
  end
  return out
end

describe("Logger", function()
  after_each(function()
    Logger.reset()
    now = 0
    Logger.set_max_cached_requests(2)
  end)

  it("no caching of non ID'd logs.  Global logs", function()
    eq({}, Logger.logs())

    local ok = pcall(Logger.debug, Logger, "test log")
    eq({}, Logger.logs())
    eq(ok, false)
  end)

  it("cache logs, keep max count", function()
    eq({}, Logger.logs())
    local logger = Logger:set_id(69)

    logger:debug("test log")

    eq({
      {
        { level = "DEBUG", id = 69, msg = "test log" },
      },
    }, l(Logger.logs()))

    local logger2 = logger:set_id(420)
    now = 1000
    logger2:error("error log")

    eq({
      {
        { level = "ERROR", id = 420, msg = "error log" },
      },
      {
        { level = "DEBUG", id = 69, msg = "test log" },
      },
    }, l(Logger.logs()))

    now = 1001
    logger:warn("warn log")

    eq({
      {
        { level = "DEBUG", id = 69, msg = "test log" },
        { level = "WARN", id = 69, msg = "warn log" },
      },
      {
        { level = "ERROR", id = 420, msg = "error log" },
      },
    }, l(Logger.logs()))

    local logger3 = logger:set_id(1337)
    now = 1002
    logger3:info("info log")

    eq({
      {
        { level = "INFO", id = 1337, msg = "info log" },
      },
      {
        { level = "DEBUG", id = 69, msg = "test log" },
        { level = "WARN", id = 69, msg = "warn log" },
      },
    }, l(Logger.logs()))
  end)

  it("path without type implies file sink", function()
    local path = vim.fn.tempname()
    Logger:configure({ level = Levels.INFO, path = path })
    Logger:set_id(4242):info("hello file sink")
    Logger:flush()

    local lines = vim.fn.readfile(path)
    eq(1, #lines)
    eq("hello file sink", vim.json.decode(lines[1]).msg)

    Logger:configure({ level = Levels.DEBUG, type = "void" })
    os.remove(path)
  end)
end)
