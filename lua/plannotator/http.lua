--- plannotator.nvim — async HTTP client (curl via vim.system)
--- Requires Neovim 0.10+ for vim.system()
local M = {}

--- Core async request.
--- @param method string   "GET" | "POST"
--- @param url    string   Full URL including scheme and path
--- @param body   table|nil  JSON-encodable body (POST only); nil for GET
--- @param callback fun(err: string|nil, data: table|nil)
function M.request(method, url, body, callback)
  local args = {
    "curl",
    "--silent",
    "--show-error",
    "--max-time", "30",
    "-X", method,
    url,
    "-H", "Content-Type: application/json",
    "-H", "Accept: application/json",
  }

  if body ~= nil then
    local ok, encoded = pcall(vim.json.encode, body)
    if not ok then
      vim.schedule(function()
        callback("Failed to encode request body: " .. tostring(encoded), nil)
      end)
      return
    end
    table.insert(args, "-d")
    table.insert(args, encoded)
  end

  vim.system(args, { text = true }, function(result)
    vim.schedule(function()
      if result.code ~= 0 then
        local err_msg = result.stderr and result.stderr ~= ""
          and result.stderr
          or ("curl exited with code " .. result.code)
        callback(err_msg, nil)
        return
      end

      if not result.stdout or result.stdout == "" then
        -- Some endpoints (e.g. approve) return empty on success — treat as ok
        callback(nil, {})
        return
      end

      local ok, decoded = pcall(vim.json.decode, result.stdout)
      if not ok then
        callback("Failed to decode response JSON: " .. tostring(decoded), nil)
        return
      end

      callback(nil, decoded)
    end)
  end)
end

--- Convenience: async GET.
--- @param base_url string  Server base URL, e.g. "http://localhost:12345"
--- @param path     string  Path + query string, e.g. "/api/plan"
--- @param callback fun(err: string|nil, data: table|nil)
function M.get(base_url, path, callback)
  M.request("GET", base_url .. path, nil, callback)
end

--- Convenience: async POST with JSON body.
--- @param base_url string
--- @param path     string
--- @param body     table|nil
--- @param callback fun(err: string|nil, data: table|nil)
function M.post(base_url, path, body, callback)
  M.request("POST", base_url .. path, body or {}, callback)
end

return M
