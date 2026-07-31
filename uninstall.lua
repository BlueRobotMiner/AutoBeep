--[=[
    uninstall.lua - WebAutoBleeper Plugin Uninstaller
    Removes the plugin from DaVinci Resolve's Workflow Integration Plugins directory.

    HOW TO RUN:
      Option A - Resolve Script Console:
        Open Workspace -> Scripts -> Console, then paste:
        dofile([[C:\Users\YourName\Desktop\AutoBeeper\uninstall.lua]])

      Option B - standalone Lua interpreter (from the AutoBeeper folder):
        lua uninstall.lua
]=]

-- ── OS detection ──────────────────────────────────────────────────────────────
local IS_WIN = package.config:sub(1, 1) == "\\"

-- ── Paths ─────────────────────────────────────────────────────────────────────
local DEST
if IS_WIN then
    DEST = "C:\\ProgramData\\Blackmagic Design\\DaVinci Resolve\\Support\\Workflow Integration Plugins\\WebAutoBleeper"
else
    DEST = "/Library/Application Support/Blackmagic Design/DaVinci Resolve/Support/Workflow Integration Plugins/WebAutoBleeper"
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

-- Detect plugin presence by checking for manifest.xml inside the folder
local function isInstalled()
    local probe = IS_WIN and (DEST .. "\\manifest.xml") or (DEST .. "/manifest.xml")
    return fileExists(probe)
end

-- ── Banner ────────────────────────────────────────────────────────────────────
print("")
print("  ====================================================")
print("   Web Auto Bleeper - Plugin Uninstaller v1.0.0")
print("  ====================================================")
print("")
log("Platform  : " .. (IS_WIN and "Windows" or "macOS"))
log("Removing  : " .. DEST)
print("")

-- ── Check installation ────────────────────────────────────────────────────────
if not isInstalled() then
    warn("Plugin not found at:")
    warn(DEST)
    warn("Nothing to uninstall.")
    print("")
    return
end

ok("Plugin found.")
print("")

-- ── Remove plugin directory ───────────────────────────────────────────────────
log("Removing plugin files...")

local removeOk
if IS_WIN then
    local code = os.execute('rmdir /S /Q "' .. DEST .. '"')
    removeOk = (code == true or code == 0)
else
    local code = os.execute('rm -rf "' .. DEST .. '"')
    removeOk = (code == true or code == 0)
end

-- ── Summary ───────────────────────────────────────────────────────────────────
print("")
print("  ====================================================")
if removeOk then
    print("   Uninstall complete!")
else
    print("   Uninstall failed — check errors above.")
end
print("  ====================================================")
print("")

if not removeOk then
    err("Could not remove " .. DEST)
    err("Try re-running as Administrator (Windows) or with sudo (macOS).")
    print("")
    return
end

ok("All plugin files removed.")
print("")

-- ── Quit-Resolve prompt ───────────────────────────────────────────────────────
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
-- Resolve's Workspace > Scripts > Console (where uninstall.lua is normally run),
-- the Fusion app must be connected to explicitly via bmd.scriptapp("Fusion").
local fusionApp = bmd ~= nil and bmd.scriptapp("Fusion") or nil

if fusionApp ~= nil then
    -- Running inside Resolve — show a Fusion UI dialog.
    -- UIManager is a property that creates UI elements, not a getter for an
    -- existing UI — there is no pre-built UI to "get" from a console script.
    local ui   = fusionApp.UIManager
    local disp = bmd.UIDispatcher(ui)
    local win  = disp:AddWindow({
        ID          = "ABUninstallDlg",
        WindowTitle = "Web Auto Bleeper — Uninstalled",
        Geometry    = { 400, 300, 480, 130 },
        ui:VGroup {
            ui:Label {
                Text     = "Web Auto Bleeper has been removed.\nQuit DaVinci Resolve now? You will need to reopen it yourself afterward.",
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
    function win.On.ABUninstallDlg.Close(ev)
        disp:ExitLoop()
    end
    win:Show()
    disp:RunLoop()
    win:Hide()
    if shouldQuit then
        ok("Quitting DaVinci Resolve. Reopen it manually to complete the uninstallation.")
        quitResolve()
    else
        log("Reopen DaVinci Resolve manually to complete the uninstallation.")
    end
else
    -- Standalone Lua — print instructions
    print("  Next steps:")
    print("    1. Reopen DaVinci Resolve manually.")
    print("    2. The plugin will no longer appear in Workflow Integrations.")
    print("")
end
