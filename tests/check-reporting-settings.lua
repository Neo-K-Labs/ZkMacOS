local file = assert(io.open("external/chobby/LuaMenu/widgets/gui_settings_window.lua"))
local source = file:read("*a")
file:close()

assert(not source:find('MakeTab("Telemetry"', 1, true))
assert(not source:find("GetTelemetryTabControls", 1, true))
assert(not source:find('Spring.SetConfigInt("MacDisableAllTelemetry"', 1, true))

local files, screenshots = {}, 0
local settings = {MacDisableAllTelemetry = 1, MacReportConfiguration = 0}
Spring = {
	GetConfigInt = function(key) return settings[key] end,
	GetGameName = function() return "" end,
	Utilities = {json = {encode = function(preferences)
		assert(preferences.game_settings.ShowFPS == 1)
		return "{}"
	end}},
	SendCommands = function(command) assert(command == "screenshot png"); screenshots = screenshots + 1 end,
}
Platform = {osFamily = "MacOS"}
WG = {Chobby = {Configuration = {game_settings = {ShowFPS = 1}}}}
widget = {}
io = {open = function(path, mode)
	if mode == "r" then return files[path] and {close = function() end} or nil end
	return {write = function(_, text) files[path] = text end, close = function() end}
end}
os = {
	rename = function(from, to) files[to] = files[from]; files[from] = nil end,
	remove = function(path) files[path] = nil end,
}
dofile("external/chobby/LuaMenu/widgets/gui_macos_display.lua")
files["macos-report-configuration"], files["macos-report-screenshot"] = "", ""
widget:Update(1)
assert(not files["macos-report-lobby.json"] and screenshots == 0)
settings.MacDisableAllTelemetry = 0
widget:Update(1)
assert(files["macos-report-lobby.json"] == "{}" and screenshots == 1)
assert(not files["macos-report-configuration"] and not files["macos-report-screenshot"])
print("PASS: Chobby honors the master switch and exports diagnostics for manual reports")
