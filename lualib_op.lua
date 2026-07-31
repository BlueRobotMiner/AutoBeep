-- lualib_op.lua — shared arg/result file boilerplate for AutoBeeper operation
-- scripts invoked as: fuscript.exe <script.lua> <argsPath> <resultPath>
-- main.js writes the args JSON to argsPath and reads the result JSON back from
-- resultPath once the process exits (stdout is not used for data, only logging).
local M = {}

-- Reads argv[1]/argv[2], decodes args JSON. Returns args table, resultPath.
function M.readArgs(json)
    local argsPath, resultPath = arg[1], arg[2]
    local args = {}
    if argsPath then
        local f = io.open(argsPath, "r")
        if f then
            args = json.decode(f:read("*a")) or {}
            f:close()
        end
    end
    return args, resultPath
end

-- Writes the result table as JSON to resultPath and exits with the matching code.
function M.finish(json, resultPath, t)
    if resultPath then
        local f = io.open(resultPath, "w")
        if f then
            f:write(json.encode(t))
            f:close()
        end
    end
    os.exit(t.success and 0 or 1)
end

return M
