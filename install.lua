--[=[
    install.lua - WebAutoBleeper Plugin Installer
    Copies the entire plugin folder into DaVinci Resolve's
    Workflow Integration Plugins directory on Windows or macOS.

    HOW TO RUN:
      Option A - Resolve Script Console:
        Open Workspace -> Scripts -> Console, then paste:
        dofile([[C:\Users\YourName\Desktop\AutoBeeper\install.lua]])

      Option B - standalone Lua interpreter (from the AutoBeeper folder):
        lua install.lua
]=]

-- ── OS detection ──────────────────────────────────────────────────────────────
local IS_WIN = package.config:sub(1, 1) == "\\"

-- ── Paths ─────────────────────────────────────────────────────────────────────
-- Source: the folder containing this script
local function scriptDir()
    local src = debug.getinfo(1, "S").source
    if src:sub(1, 1) == "@" then src = src:sub(2) end
    src = src:gsub("\\", "/")
    return src:match("^(.*/)") or "./"
end

local SRC = scriptDir()
-- Strip trailing slash for shell commands
local SRC_BARE = SRC:gsub("/$", "")

local PLUGINS_ROOT, DEST
if IS_WIN then
    PLUGINS_ROOT = "C:\\ProgramData\\Blackmagic Design\\DaVinci Resolve\\Support\\Workflow Integration Plugins"
    DEST         = PLUGINS_ROOT .. "\\WebAutoBleeper"
else
    PLUGINS_ROOT = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Support/Workflow Integration Plugins"
    DEST         = PLUGINS_ROOT .. "/WebAutoBleeper"
end

-- ── Helpers ───────────────────────────────────────────────────────────────────
local function log(msg)  print("  " .. msg) end
local function ok(msg)   print("  [OK]  " .. msg) end
local function err(msg)  print("  [ERR] " .. msg) end
local function warn(msg) print("  [!!]  " .. msg) end

local function fileExists(path)
    local f = io.open(path, "rb")
    if f then f:close() return true end
    return false
end

-- ── Banner ────────────────────────────────────────────────────────────────────
print("")
print("  ====================================================")
print("   Web Auto Bleeper - Plugin Installer v1.0.0")
print("  ====================================================")
print("")
log("Platform : " .. (IS_WIN and "Windows" or "macOS"))
log("Source   : " .. SRC_BARE)
log("Target   : " .. DEST)
print("")

-- ── Step 1: Sanity-check source ───────────────────────────────────────────────
-- Make sure we're running from the right folder by confirming manifest.xml exists.
local manifestPath = SRC .. "manifest.xml"
if not fileExists(manifestPath) then
    err("manifest.xml not found in source folder.")
    err("Run this script from the AutoBeeper project folder.")
    err("Aborted.")
    print("")
    return
end
ok("Source folder verified.")

-- ── Step 2: Create destination folder ────────────────────────────────────────
print("")
log("Creating plugin folder...")

if IS_WIN then
    os.execute('if not exist "' .. DEST .. '" mkdir "' .. DEST .. '"')
else
    os.execute('mkdir -p "' .. DEST .. '"')
end
ok("Folder ready: " .. DEST)

-- ── Step 3: Copy all files recursively ───────────────────────────────────────
print("")
log("Copying all plugin files...")

local copyOk
if IS_WIN then
    -- xcopy flags: /E = all subdirs incl. empty, /I = treat dest as dir, /Y = no prompts, /Q = quiet
    local cmd = 'xcopy "' .. SRC_BARE .. '\\*" "' .. DEST .. '\\" /E /I /Y /Q'
    local code = os.execute(cmd)
    copyOk = (code == true or code == 0)
else
    -- cp -r copies source contents into dest
    local cmd = 'cp -r "' .. SRC_BARE .. '/." "' .. DEST .. '/"'
    local code = os.execute(cmd)
    copyOk = (code == true or code == 0)
end

if copyOk then
    ok("All files copied successfully.")
else
    warn("Copy command returned a non-zero exit code.")
    warn("If files are missing, re-run as Administrator (Windows) or with sudo (macOS).")
end

-- ── Step 4: Verify key files landed ──────────────────────────────────────────
print("")
log("Verifying key files...")

local required = { "manifest.xml", "index.html", "autobeeper_main.lua", "transcribe_vertical.lua", "transcribe_horizontal.lua", "lualib_json.lua", "lualib_op.lua", "lualib_resolve.lua", "main.js", "package.json" }
local allOk = true

for _, f in ipairs(required) do
    local destFile = IS_WIN and (DEST .. "\\" .. f) or (DEST .. "/" .. f)
    if fileExists(destFile) then
        ok(f)
    else
        err(f .. " - NOT FOUND at destination")
        allOk = false
    end
end

-- ── Summary ───────────────────────────────────────────────────────────────────
print("")
print("  ====================================================")
if allOk then
    print("   Installation complete!")
else
    print("   Installed with warnings - check errors above.")
end
print("  ====================================================")
print("")

-- ── Step 5: Quit-Resolve prompt ───────────────────────────────────────────────
-- This only terminates Resolve — it does NOT relaunch it. The user must reopen
-- Resolve manually; nothing here attempts an automatic restart.
local function quitResolve()
    if IS_WIN then
        os.execute('taskkill /IM "Resolve.exe" /F')
    else
        os.execute('killall "DaVinci Resolve"')
    end
end

-- `app`/`fu` are only auto-injected in the Fusion page's own console — from
-- Resolve's Workspace > Scripts > Console (where install.lua is normally run),
-- the Fusion app must be connected to explicitly via bmd.scriptapp("Fusion").
local fusionApp = bmd ~= nil and bmd.scriptapp("Fusion") or nil

if fusionApp ~= nil then
    -- Running inside Resolve — show a Fusion UI dialog.
    -- UIManager is a property that creates UI elements, not a getter for an
    -- existing UI — there is no pre-built UI to "get" from a console script.
    local ui   = fusionApp.UIManager
    local disp = bmd.UIDispatcher(ui)
    local win  = disp:AddWindow({
        ID          = "ABInstallDlg",
        WindowTitle = "Web Auto Bleeper — Installed",
        Geometry    = { 400, 300, 480, 130 },
        ui:VGroup {
            ui:Label {
                Text     = "Installation complete.\nQuit DaVinci Resolve now? You will need to reopen it yourself afterward to activate the plugin.",
                WordWrap = true,
            },
            ui:HGroup {
                ui:Button { ID = "btnQuit",  Text = "Quit Resolve Now" },
                ui:Button { ID = "btnLater", Text = "Not Now"          },
            },
        },
    })
    local shouldQuit = false
    function win.On.btnQuit.Clicked(ev)
        shouldQuit = true
        disp:ExitLoop()
    end
    function win.On.btnLater.Clicked(ev)
        disp:ExitLoop()
    end
    function win.On.ABInstallDlg.Close(ev)
        disp:ExitLoop()
    end
    win:Show()
    disp:RunLoop()
    win:Hide()
    if shouldQuit then
        ok("Quitting DaVinci Resolve. Reopen it manually when ready to use the plugin.")
        quitResolve()
    else
        log("Reopen DaVinci Resolve manually when ready to use the plugin.")
    end
else
    -- Standalone Lua — print instructions
    print("  Next steps:")
    print("    1. Restart DaVinci Resolve.")
    print("    2. Open  Workspace -> Workflow Integrations.")
    print("    3. Select  'Web Auto Bleeper Subclip Engine'.")
    print("")
end
