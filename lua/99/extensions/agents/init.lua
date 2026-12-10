local helpers = require("99.extensions.agents.helpers")
local M = {}

--- @class _99.Agents.Rule
--- @docs included
--- @field name string
--- @field path string
--- @field absolute_path string?

--- @class _99.Agents.Rules
--- @field custom _99.Agents.Rule[]
--- @field by_name table<string, _99.Agents.Rule[]>

--- @class _99.Agents.Agent
--- @field rules _99.Agents.Rules

--- @param map table<string, _99.Agents.Rule[]>
--- @param rules _99.Agents.Rule[]
local function add_rule_by_name(map, rules)
  for _, r in ipairs(rules) do
    if map[r.name] == nil then
      map[r.name] = {}
    end
    table.insert(map[r.name], r)
  end
end

--- @param _99 _99.State
--- @return _99.Agents.Rules
function M.rules(_99)
  local custom = {}
  for _, path in ipairs(_99.completion.custom_rules or {}) do
    local custom_rules = helpers.ls(path)
    for _, r in ipairs(custom_rules) do
      table.insert(custom, r)
    end
  end

  local by_name = {}
  add_rule_by_name(by_name, custom)
  return {
    by_name = by_name,
    custom = custom,
  }
end

--- @param rules _99.Agents.Rules
--- @return _99.Agents.Rule[]
function M.rules_to_items(rules)
  local items = {}
  for _, rule in ipairs(rules.custom or {}) do
    table.insert(items, rule)
  end
  return items
end

--- @param rules _99.Agents.Rules
--- @param path string
--- @return _99.Agents.Rule | nil
function M.get_rule_by_path(rules, path)
  for _, rule in ipairs(rules.custom or {}) do
    if rule.path == path then
      return rule
    end
  end
  return nil
end

--- @param rules _99.Agents.Rules
--- @param token string
--- @return boolean
function M.is_rule(rules, token)
  for _, rule in ipairs(rules.custom or {}) do
    if rule.path == token or rule.name == token then
      return true
    end
  end
  return false
end

--- @param rules _99.Agents.Rules
--- @param prompt string
--- @return {names: string[], rules: _99.Agents.Rules[]}
function M.by_name(rules, prompt)
  --- @type table<string, boolean>
  local found = {}

  --- @type string[]
  local names = {}

  --- @type _99.Agents.Rule[]
  local out_rules = {}
  for word in prompt:gmatch("%S+") do
    if word:sub(1, 1) == "#" then
      local w = word:sub(2)
      local rules_by_name = rules.by_name[w]
      if rules_by_name and found[w] == nil then
        for _, r in ipairs(rules_by_name) do
          table.insert(out_rules, r)
        end
        table.insert(names, w)
        found[w] = true
      end
    end
  end

  return {
    names = names,
    rules = out_rules,
  }
end

--- @param rule _99.Agents.Rule
--- @return string | nil
function M.get_rule_content(rule)
  local file_path = rule.absolute_path or rule.path
  local ok, file = pcall(io.open, file_path, "r")
  if not ok or not file then
    return nil
  end
  local ok_read, content = pcall(file.read, file, "*a")
  if not ok_read then
    return nil
  end

  pcall(file.close, file)
  return string.format("<%s>\n%s\n</%s>", rule.name, content, rule.name)
end

--- subsequence match, case-insensitive: "rfrsh" matches "refresh"
--- @param name string
--- @param query string
--- @return boolean
local function fuzzy_match(name, query)
  local haystack = name:lower()
  local pos = 1
  local needle = query:lower()
  for i = 1, #needle do
    local found = haystack:find(needle:sub(i, i), pos, true)
    if not found then
      return false
    end
    pos = found + 1
  end
  return true
end

--- @param _99 _99.State
--- @return _99.CompletionProvider
function M.completion_provider(_99)
  return {
    trigger = "#",
    name = "rules",
    get_items = function(query)
      local agent_rules = M.rules_to_items(_99.rules)
      local items = {}
      for _, rule in ipairs(agent_rules) do
        if query == nil or query == "" or fuzzy_match(rule.name, query) then
          local docs = helpers.head(rule.absolute_path or rule.path)
          table.insert(items, {
            label = rule.name,
            insertText = "#" .. rule.path,
            filterText = "#" .. rule.name,
            kind = 12, -- LSP CompletionItemKind.Value
            documentation = { kind = "markdown", value = docs },
            detail = "Rule: " .. rule.path,
          })
        end
      end
      return items
    end,
    is_valid = function(token)
      return M.is_rule(_99.rules, token)
    end,
    resolve = function(token)
      local rule = M.get_rule_by_path(_99.rules, token)
      if not rule then
        return nil
      end
      return M.get_rule_content(rule)
    end,
  }
end

return M
