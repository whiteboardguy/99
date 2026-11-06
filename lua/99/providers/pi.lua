local BaseProvider = require("99.providers.base")
local utils = require("99.utils")

local decode_json_line = utils.decode_json_line
local truncate = utils.truncate

--- status-area lines must stay short: the visible region is only a couple of
--- rows tall and a full text part would drown it out
local STATUS_TEXT_MAX = 160

--- @class PiProvider : _99.Providers.BaseProvider
local PiProvider = setmetatable({}, { __index = BaseProvider })

--- pi reports terminal failures in the event stream even with a zero exit
PiProvider._error_is_terminal = true

--- TEST ONLY: override catalog / agent-dir locations
PiProvider._catalog_path_override = nil
PiProvider._agent_dir_override = nil

--- @return string
local function pi_agent_dir()
  if PiProvider._agent_dir_override then
    return PiProvider._agent_dir_override
  end
  return vim.env.PI_CODING_AGENT_DIR or vim.fn.expand("~/.pi/agent")
end

--- @return string
local function pi_catalog_path()
  if PiProvider._catalog_path_override then
    return PiProvider._catalog_path_override
  end
  return pi_agent_dir() .. "/models-store.json"
end

--- @param path string
--- @return any | nil
local function read_json(path)
  if vim.fn.filereadable(path) == 0 then
    return nil
  end
  local ok, lines = pcall(vim.fn.readfile, path)
  if not ok then
    return nil
  end
  local decoded_ok, decoded = pcall(vim.json.decode, table.concat(lines, "\n"))
  if not decoded_ok or type(decoded) ~= "table" then
    return nil
  end
  return decoded
end

--- pi --mode json assistant text lives in message content arrays:
--- [{type = "text", text = ...}, ...].  concatenate the non-empty text
--- entries of one message into its full text.
---
--- @param content any message content array
--- @return string | nil
local function text_from_pi_content(content)
  if type(content) ~= "table" then
    return nil
  end
  local parts = {}
  for _, entry in ipairs(content) do
    if
      type(entry) == "table"
      and entry.type == "text"
      and type(entry.text) == "string"
      and vim.trim(entry.text) ~= ""
    then
      table.insert(parts, entry.text)
    end
  end
  if #parts == 0 then
    return nil
  end
  return table.concat(parts, "")
end

--- tool results carry their output in the same content-block array as
--- assistant messages.  plain strings are also accepted for older events.
---
--- @param result any
--- @return string | nil
local function tool_result_text(result)
  if type(result) == "string" then
    return vim.trim(result) ~= "" and result or nil
  end
  if type(result) == "table" then
    return text_from_pi_content(result.content)
  end
  return nil
end

--- @param value any
--- @return string | nil
local function error_text(value)
  if type(value) == "string" then
    return vim.trim(value) ~= "" and value or nil
  end
  if type(value) == "table" then
    if type(value.message) == "string" then
      return value.message
    end
    if type(value.error) == "string" then
      return value.error
    end
    if
      type(value.error) == "table" and type(value.error.message) == "string"
    then
      return value.error.message
    end
  end
  return nil
end

--- pi reports a failed or aborted assistant turn in the event stream even
--- when the process exits zero.  the assistant message's terminal stopReason
--- is authoritative; errorMessage usually carries the useful text.
---
--- @param message any
--- @return string | nil
local function assistant_message_error(message)
  if type(message) ~= "table" or message.role ~= "assistant" then
    return nil
  end
  local reason = message.stopReason
  if reason == "error" then
    return message.errorMessage or "pi assistant response failed"
  end
  if reason == "aborted" then
    return message.errorMessage or "pi request was aborted"
  end
  if reason == "length" then
    return "pi response hit the output token limit (stopReason: length)"
  end
  return nil
end

--- pi's configured default model.  settings.json wins (the same pair the
--- interactive /model picker saves); models.json is the next best source so a
--- custom-endpoint user still gets a real id.  "" means "let pi choose":
--- _build_command omits --model in that case instead of pinning a stale id.
---
--- @return string
local function pi_default_model()
  local settings = read_json(pi_agent_dir() .. "/settings.json") or {}
  local provider = settings.defaultProvider
  local model = settings.defaultModel
  if type(model) == "string" and vim.trim(model) ~= "" then
    model = vim.trim(model)
    if type(provider) == "string" and provider ~= "" then
      local prefix = provider .. "/"
      if model:sub(1, #prefix) ~= prefix then
        return prefix .. model
      end
    end
    return model
  end

  local models_config = read_json(pi_agent_dir() .. "/models.json")
  local providers = type(models_config) == "table" and models_config.providers
    or nil
  if type(providers) == "table" then
    local function first_model(id)
      local config = providers[id]
      if
        type(config) == "table"
        and type(config.models) == "table"
        and type(config.models[1]) == "table"
        and type(config.models[1].id) == "string"
      then
        return config.models[1].id
      end
      return nil
    end

    if type(provider) == "string" and provider ~= "" then
      local model_id = first_model(provider)
      if model_id then
        return provider .. "/" .. model_id
      end
    end

    local ids = {}
    for id in pairs(providers) do
      table.insert(ids, id)
    end
    table.sort(ids)
    for _, id in ipairs(ids) do
      local model_id = first_model(id)
      if model_id then
        return id .. "/" .. model_id
      end
    end
  end
  return ""
end

--- @param query string
--- @param context _99.Prompt
--- @return string[]
function PiProvider._build_command(_, query, context)
  local state = context._99
  local cmd = { "pi" }

  --- pi exits zero after a failed turn, so sessions are not required for
  --- correctness; keep them off unless the user asks for persistence.
  if not state or state.pi_no_session_persistence ~= false then
    table.insert(cmd, "--no-session")
  end
  table.insert(cmd, "--mode")
  table.insert(cmd, "json")

  local thinking = "max"
  if state and state.pi_thinking then
    thinking = state.pi_thinking
  end
  if type(thinking) == "string" and thinking ~= "" then
    table.insert(cmd, "--thinking")
    table.insert(cmd, thinking)
  end

  --- an empty model means "use pi's own default"; do not pass an empty flag
  if type(context.model) == "string" and context.model ~= "" then
    table.insert(cmd, "--model")
    table.insert(cmd, context.model)
  end

  table.insert(cmd, "-p")
  table.insert(cmd, query)
  return cmd
end

--- pi --mode json emits newline-delimited session events.  the final
--- assistant text surfaces in message_end events (message.role ==
--- "assistant" with a content array), mirrored in the agent_end messages
--- array; streaming text_end updates carry the same payload per message.
--- extraction takes the last non-empty assistant text across all three so
--- the stdout fallback never leaks a raw JSON envelope as success text.
---
--- @param _ self
--- @param stdout_text string | nil
--- @return string | nil
function PiProvider._extract_response(_, stdout_text)
  if not stdout_text then
    return nil
  end

  local last_text = nil
  for _, line in ipairs(vim.split(stdout_text, "\n", { trimempty = true })) do
    local ev = decode_json_line(line)
    if ev then
      if
        ev.type == "message_end"
        and type(ev.message) == "table"
        and ev.message.role == "assistant"
      then
        local text = text_from_pi_content(ev.message.content)
        if text then
          last_text = text
        end
      elseif ev.type == "agent_end" and type(ev.messages) == "table" then
        for _, msg in ipairs(ev.messages) do
          if type(msg) == "table" and msg.role == "assistant" then
            local text = text_from_pi_content(msg.content)
            if text then
              last_text = text
            end
          end
        end
      elseif
        ev.type == "message_update"
        and type(ev.assistantMessageEvent) == "table"
      then
        local ame = ev.assistantMessageEvent
        if
          ame.type == "text_end"
          and type(ame.content) == "string"
          and vim.trim(ame.content) ~= ""
        then
          last_text = ame.content
        end
      end
    end
  end
  return last_text
end

--- A failed or aborted turn still exits zero in JSON mode.  The final
--- assistant message's stopReason is authoritative, so errors streamed
--- during an attempt that pi later retried do not fail a successful run.
--- stderr is the fallback for startup failures pi reports there (unknown
--- model, bad flag) with no events on stdout.
---
--- @param _ self
--- @param stdout_text string | nil
--- @param stderr_text string | nil
--- @return string | nil
function PiProvider._extract_error(_, stdout_text, stderr_text)
  local last_assistant = nil
  local last_stream_error = nil
  local retry_error = nil
  local compaction_error = nil
  local extension_error = nil
  local aborted = false

  if stdout_text then
    for _, line in ipairs(vim.split(stdout_text, "\n", { trimempty = true })) do
      local ev = decode_json_line(line)
      if ev then
        if
          ev.type == "message_update"
          and type(ev.assistantMessageEvent) == "table"
        then
          local ame = ev.assistantMessageEvent
          if ame.type == "error" then
            last_stream_error = error_text(ame.error)
              or error_text(ame.reason)
              or "pi stream error"
          end
        elseif
          ev.type == "message_end"
          and type(ev.message) == "table"
          and ev.message.role == "assistant"
          and ev.message.stopReason ~= "pending"
        then
          last_assistant = ev.message
        elseif ev.type == "agent_settled" then
          aborted = ev.aborted == true
          if not aborted then
            last_stream_error = nil
          end
        elseif ev.type == "auto_retry_end" then
          if ev.success == false then
            retry_error = error_text(ev.finalError)
              or error_text(ev.errorMessage)
              or "pi retry failed"
          else
            retry_error = nil
          end
        elseif ev.type == "compaction_end" then
          compaction_error = error_text(ev.errorMessage)
        elseif ev.type == "extension_error" then
          extension_error = error_text(ev.error) or "pi extension error"
        end
      end
    end
  end

  if last_assistant then
    local message_error = assistant_message_error(last_assistant)
    if message_error then
      return message_error
    end
    --- a completed assistant turn wins: retries / compaction recovered
    return nil
  end

  if retry_error then
    return retry_error
  end
  if compaction_error then
    return compaction_error
  end
  if aborted then
    return "pi request was aborted"
  end
  if extension_error then
    return extension_error
  end
  if last_stream_error then
    return last_stream_error
  end

  local stderr_trimmed = vim.trim(stderr_text or "")
  if stderr_trimmed ~= "" then
    return stderr_trimmed
  end
  return nil
end

--- Map a raw stdout line to the text shown in the status area.  pi JSON
--- events render as their meaningful payload (streaming text, thinking,
--- tool call, error, final message) instead of the raw envelope; non-JSON
--- lines pass through untouched so plain-text output keeps working.
--- thinking deltas render under a "Thinking> " marker so reasoning stays
--- visually separate from answer text.
---
--- @param _ self
--- @param line string
--- @return string | nil nil hides the line entirely
function PiProvider._stdout_line_to_display(_, line)
  local trimmed = vim.trim(line or "")
  if trimmed == "" then
    return nil
  end

  local ev = decode_json_line(line)
  if not ev then
    return trimmed
  end

  if
    ev.type == "message_update" and type(ev.assistantMessageEvent) == "table"
  then
    local ame = ev.assistantMessageEvent
    if
      ame.type == "text_delta"
      and type(ame.delta) == "string"
      and vim.trim(ame.delta) ~= ""
    then
      return truncate(ame.delta, STATUS_TEXT_MAX)
    end
    if
      ame.type == "text_end"
      and type(ame.content) == "string"
      and vim.trim(ame.content) ~= ""
    then
      return truncate(ame.content, STATUS_TEXT_MAX)
    end
    if
      ame.type == "thinking_delta"
      and type(ame.delta) == "string"
      and vim.trim(ame.delta) ~= ""
    then
      --- thinking streams fragment by fragment; only finished blocks
      --- (thinking_end) reach the status area
      return nil
    end
    if
      ame.type == "thinking_end"
      and type(ame.content) == "string"
      and vim.trim(ame.content) ~= ""
    then
      return "Thinking> "
        .. truncate(utils.one_line(ame.content), STATUS_TEXT_MAX)
    end
    if ame.type == "toolcall_start" then
      if type(ame.toolName) == "string" and ame.toolName ~= "" then
        return "tool: " .. ame.toolName
      end
      return "tool"
    end
    if ame.type == "error" then
      local msg = error_text(ame.error)
        or error_text(ame.reason)
        or "pi stream error"
      return "error: " .. truncate(utils.one_line(msg), STATUS_TEXT_MAX)
    end
    return nil
  end

  if ev.type == "tool_execution_start" then
    if type(ev.toolName) == "string" and ev.toolName ~= "" then
      return "tool: " .. ev.toolName
    end
    return "tool"
  end

  if ev.type == "tool_execution_end" then
    if ev.isError then
      local text = tool_result_text(ev.result)
      if not text then
        text = utils.one_line(vim.inspect(ev.result))
      end
      return "error: " .. truncate(text, STATUS_TEXT_MAX)
    end
    return nil
  end

  if ev.type == "auto_retry_start" then
    local attempt = tonumber(ev.attempt) or 1
    local max_attempts = tonumber(ev.maxAttempts) or 0
    local count = max_attempts > 0 and (attempt .. "/" .. max_attempts)
      or tostring(attempt)
    local reason = error_text(ev.errorMessage)
    if reason then
      return "retry "
        .. count
        .. ": "
        .. truncate(utils.one_line(reason), STATUS_TEXT_MAX)
    end
    return "retry " .. count
  end

  if ev.type == "auto_retry_end" then
    if ev.success == false then
      local reason = error_text(ev.finalError) or "retry failed"
      return "error: " .. truncate(utils.one_line(reason), STATUS_TEXT_MAX)
    end
    return nil
  end

  if ev.type == "compaction_start" then
    return "compacting: " .. tostring(ev.reason or "threshold")
  end

  if ev.type == "compaction_end" then
    if type(ev.errorMessage) == "string" and ev.errorMessage ~= "" then
      return "error: "
        .. truncate(utils.one_line(ev.errorMessage), STATUS_TEXT_MAX)
    end
    if ev.aborted then
      return "compaction aborted"
    end
    return "compacted"
  end

  if ev.type == "extension_error" then
    local msg = error_text(ev.error) or "extension error"
    return "error: " .. truncate(utils.one_line(msg), STATUS_TEXT_MAX)
  end

  if ev.type == "thinking_level_changed" then
    if type(ev.level) == "string" and ev.level ~= "" then
      return "thinking: " .. ev.level
    end
    return nil
  end

  if ev.type == "session_info_changed" then
    if type(ev.name) == "string" and ev.name ~= "" then
      return "session: " .. truncate(ev.name, STATUS_TEXT_MAX)
    end
    return nil
  end

  if ev.type == "agent_settled" then
    if ev.aborted then
      return "aborted"
    end
    return nil
  end

  if
    ev.type == "message_end"
    and type(ev.message) == "table"
    and ev.message.role == "assistant"
  then
    local message_error = assistant_message_error(ev.message)
    if message_error then
      return "error: "
        .. truncate(utils.one_line(message_error), STATUS_TEXT_MAX)
    end
    local text = text_from_pi_content(ev.message.content)
    if text then
      return truncate(text, STATUS_TEXT_MAX)
    end
    return nil
  end

  --- session / turn_start / turn_end / agent_start / agent_end /
  --- message_start / user messages carry no user-visible content worth a
  --- status row
  return nil
end

--- @return string
function PiProvider._get_provider_name()
  return "PiProvider"
end

--- @return string
function PiProvider._get_default_model()
  return pi_default_model()
end

--- pi's configured startup thinking level.  nil means "no preference";
--- callers keep the 99 default in that case.
---
--- @return string | nil
function PiProvider._get_default_thinking()
  local settings = read_json(pi_agent_dir() .. "/settings.json") or {}
  local level = settings.defaultThinkingLevel
  if type(level) ~= "string" then
    return nil
  end
  for _, candidate in ipairs(PiProvider.THINKING_LEVELS) do
    if candidate == level then
      return level
    end
  end
  return nil
end

function PiProvider.fetch_models(callback)
  vim.system({ "pi", "--list-models" }, { text = true }, function(obj)
    vim.schedule(function()
      if obj.code ~= 0 then
        callback(nil, "Failed to fetch models from pi")
        return
      end
      --- `pi --list-models` prints a header plus whitespace-separated
      --- rows: provider, model, context, ...  the model column may carry a
      --- leading "~" marker, which is not part of the id.  return the full
      --- provider/model reference pi accepts through --model; model ids
      --- themselves may contain slashes.
      local models = {}
      local seen = {}
      for _, line in
        ipairs(vim.split(obj.stdout or "", "\n", { trimempty = true }))
      do
        local provider, id = vim.trim(line):match("^(%S+)%s+(%S+)")
        if provider and id and provider ~= "provider" then
          id = id:gsub("^~", "")
          local ref = provider .. "/" .. id
          if id ~= "" and not seen[ref] then
            table.insert(models, ref)
            seen[ref] = true
          end
        end
      end
      callback(models, nil)
    end)
  end)
end

--- pi thinking levels in canonical order, mirroring pi's
--- EXTENDED_THINKING_LEVELS
PiProvider.THINKING_LEVELS =
  { "off", "minimal", "low", "medium", "high", "xhigh", "max" }

--- supported thinking levels for one catalog entry, mirroring pi's
--- getSupportedThinkingLevels: non-reasoning models offer off only, null
--- map entries are hidden, and xhigh/max need an explicit mapping.
---
--- @param entry any decoded catalog model
--- @return string[]
local function pi_supported_thinking_levels(entry)
  if type(entry) ~= "table" or not entry.reasoning then
    return { "off" }
  end
  local map = entry.thinkingLevelMap
  if type(map) ~= "table" then
    map = {}
  end
  local out = {}
  for _, level in ipairs(PiProvider.THINKING_LEVELS) do
    local mapped = map[level]
    --- null entries are hidden; xhigh/max need an explicit mapping
    local hidden = mapped == vim.NIL
      or ((level == "xhigh" or level == "max") and mapped == nil)
    if not hidden then
      table.insert(out, level)
    end
  end
  return out
end

--- pi's local catalogs come in two shapes: models-store.json is keyed by
--- provider (remote-catalog cache after a refresh), while models.json is
--- {providers = {<id> = {models = {...}}}}.  flatten both into entries
--- carrying their provider id so a full provider/model reference can be
--- matched unambiguously.
---
--- @param store any
--- @return any[]
local function pi_catalog_entries(store)
  local out = {}
  if type(store) ~= "table" then
    return out
  end
  for provider_id, provider_data in pairs(store) do
    if
      type(provider_data) == "table"
      and type(provider_data.models) == "table"
    then
      for _, entry in ipairs(provider_data.models) do
        if type(entry) == "table" then
          if entry.provider == nil then
            entry = vim.tbl_extend("keep", { provider = provider_id }, entry)
          end
          table.insert(out, entry)
        end
      end
    end
  end
  return out
end

--- find a catalog entry by model id.  a full "provider/model" reference
--- matches the provider first, then falls back to the bare id so existing
--- configurations keep working.
---
--- @param models any[] decoded catalog models
--- @param model string
--- @return any|nil
local function pi_find_model(models, model)
  for _, entry in ipairs(models) do
    if type(entry) == "table" and entry.id == model then
      return entry
    end
  end

  local provider_id, rest = model:match("^([^/]+)/(.+)$")
  if provider_id then
    for _, entry in ipairs(models) do
      if
        type(entry) == "table"
        and entry.provider == provider_id
        and entry.id == rest
      then
        return entry
      end
    end
    for _, entry in ipairs(models) do
      if type(entry) == "table" and entry.id == rest then
        return entry
      end
    end
  end
  return nil
end

--- thinking levels the given model supports, read from pi's local model
--- catalogs (models.json first, then models-store.json).  falls back to the
--- full level list when the catalogs are missing, unreadable, or have no
--- entry: pi clamps unknown levels server-side, so offering them never
--- breaks a request.
---
--- @param model string
--- @param callback fun(levels: string[]|nil, err: string|nil): nil
function PiProvider.fetch_thinking_levels(model, callback)
  local catalog = {}

  if PiProvider._catalog_path_override then
    vim.list_extend(catalog, pi_catalog_entries(read_json(pi_catalog_path())))
  else
    local models_config = read_json(pi_agent_dir() .. "/models.json")
    local providers = type(models_config) == "table" and models_config.providers
      or nil
    vim.list_extend(catalog, pi_catalog_entries(providers))
    vim.list_extend(catalog, pi_catalog_entries(read_json(pi_catalog_path())))
  end

  if #catalog == 0 then
    callback(vim.list_extend({}, PiProvider.THINKING_LEVELS), nil)
    return
  end

  local entry = pi_find_model(catalog, model)
  if not entry then
    callback(vim.list_extend({}, PiProvider.THINKING_LEVELS), nil)
    return
  end
  callback(pi_supported_thinking_levels(entry), nil)
end

return PiProvider
