local popen = io.popen
local file = assert(io.open("external/chobby/LuaMenu/widgets/gui_settings_window.lua"))
local source = file:read("*a")
file:close()

assert(not source:find('MakeTab("Telemetry"', 1, true))
assert(not source:find("GetTelemetryTabControls", 1, true))
assert(not source:find('Spring.SetConfigInt("MacDisableAllTelemetry"', 1, true))

local files, screenshots = {}, 0
local now = 0
local settings = {MacDisableAllTelemetry = 1, MacReportConfiguration = 0}
Spring = {
	GetTimer = function() return now end,
	DiffTimers = function(current, previous) return current - previous end,
	GetConfigInt = function(key) return settings[key] end,
	GetGameName = function() return "" end,
	Utilities = {json = {encode = function(preferences)
		assert(preferences.game_settings.ShowFPS == 1)
		return "{}"
	end}},
	CreateDir = function(path) assert(path == "screenshots") end,
}
gl = {
	GetViewSizes = function() return 1280, 720 end,
	SaveImage = function(x, y, width, height, path)
		assert(x == 0 and y == 0 and width == 1280 and height == 720)
		assert(path == "screenshots/macos-report-lobby.png")
		screenshots = screenshots + 1
	end,
}
Platform = {osFamily = "MacOS"}
WG = {Chobby = {Configuration = {game_settings = {ShowFPS = 1}}}}
widget = {}
io = {open = function(path, mode)
	if mode == "r" then return files[path] and {read = function() return files[path] end, close = function() end} or nil end
	return {write = function(_, text) files[path] = text end, close = function() end}
end}
os = {
	rename = function(from, to) files[to] = files[from]; files[from] = nil end,
	remove = function(path) files[path] = nil end,
}
local patch = assert(popen("patch -s -f -o - external/chobby/LuaMenu/widgets/gui_macos_display.lua patches/gui_macos_display.patch"))
assert(loadstring(patch:read("*a")))()
assert(patch:close())
files["macos-report-configuration"], files["macos-report-screenshot"] = "", ""
now = 1
widget:Update()
assert(not files["macos-report-lobby.json"] and screenshots == 0)
settings.MacDisableAllTelemetry = 0
now = 1.5
widget:Update()
assert(not files["macos-report-lobby.json"] and screenshots == 0)
now = 2
widget:Update()
assert(screenshots == 0)
widget:DrawScreen()
widget:DrawScreen()
assert(files["macos-report-lobby.json"] == "{}" and screenshots == 1)
assert(not files["macos-report-configuration"] and not files["macos-report-screenshot"])
files["macos-report-screenshot"] = ""
now = 3
widget:Update()
settings.MacDisableAllTelemetry = 1
widget:DrawScreen()
assert(screenshots == 1)
print("PASS: Chobby honors the master switch and exports diagnostics for manual reports")

local token = "01234567-89ab-cdef-0123-456789abcdef"
files["macos-launch-request"] = token
widget:DrawScreen()
assert(not files["macos-lobby-ready"])
WG.Chobby.interfaceRoot, WG.Chobby.lobbyInterfaceHolder = {}, {}
widget:DrawScreen()
assert(not files["macos-lobby-ready"])
settings.MacDisableAllTelemetry = 0
widget:DrawScreen()
assert(files["macos-lobby-ready"] == token and WG.MacLaunchToken == token)
files["macos-lobby-ready"] = nil
widget:DrawScreen()
assert(not files["macos-lobby-ready"])
print("PASS: Chobby signals the first ready draw once")
