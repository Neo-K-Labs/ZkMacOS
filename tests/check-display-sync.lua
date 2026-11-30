-- Run from the workspace root with luajit.
local config = {MacRetinaMode = 1}
local gamePrompts = 0
Platform = {osFamily = "MacOS", gpuVendor = "Test GPU"}
Spring = {
	Orig = {GetViewSizes = function() return 1488, 813 end},
	GetConfigInt = function(key, fallback) return config[key] == nil and fallback or config[key] end,
	SetConfigInt = function(key, value) config[key] = value end,
	Echo = function() end,
}
widgetHandler = {RemoveCallIn = function() end, RemoveWidget = function() error("unexpected removal") end}
local configuration = {
	gameConfig = {},
	settingsMenuValues = {}, game_settings = {},
}
configuration.gameConfig.settingsConfig, configuration.gameConfig.settingsNames, configuration.gameConfig.settingsDefault =
	dofile("external/chobby/LuaMenu/configs/gameConfig/zk/settingsMenu.lua")
assert(not configuration.gameConfig.settingsNames.DisplayMode and not configuration.gameConfig.settingsNames.LobbyDisplayMode)
for _, platform in ipairs({"Windows", "Linux"}) do
	Platform.osFamily = platform
	local _, names = dofile("external/chobby/LuaMenu/configs/gameConfig/zk/settingsMenu.lua")
	assert(names.DisplayMode and names.LobbyDisplayMode)
end
Platform.osFamily = "MacOS"
WG = {
	Chobby = {Configuration = configuration},
	Chili = {
		Window = {New = function() gamePrompts = gamePrompts + 1; return {Dispose = function() end} end},
		TextBox = {New = function() end}, Button = {New = function() end},
	},
}
config.MacRetinaMode = 2
widget = {}
dofile("external/chobby/macos/game-data/LuaUI/Widgets/gui_macos_display.lua")
widget:Initialize()
assert(options.retina.value == "2" and options.retina.noSave)
options.retina.value = "0"
options.retina:OnChange()
assert(config.MacRetinaMode == 0)
assert(configuration.settingsMenuValues.MacRetinaMode == nil)
assert(gamePrompts == 1)
options.retina:OnChange()
assert(gamePrompts == 1) -- Selecting the same saved mode needs no prompt.
config.MacRetinaMode = 1
widget = {}
dofile("external/chobby/macos/game-data/LuaUI/Widgets/gui_macos_display.lua")
assert(options.retina.value == "1")

-- Old lobby and game modes must not change the engine window during a match.
configuration.lobby_fullscreen = 2
configuration.game_fullscreen = 3
configuration.macAutomaticCrashReporting = false
configuration.settingsToSendExternal = {}
configuration.SetSpringsettingsValue = function(_, key, value)
	assert(key ~= "Fullscreen" and key ~= "WindowBorderless" and not key:find("^WindowPos"), key)
	config[key] = value
end
config.MacWindowMode, config.Fullscreen = 1, 1
config.WindowPosX, config.WindowPosY = 100, 120
config.XResolutionWindowed, config.YResolutionWindowed = 900, 600
Spring.GetScreenGeometry = function() return 1488, 813 end
Spring.GetWindowGeometry = function() error("Chobby should leave native geometry alone") end
Spring.Utilities = {TableEcho = function() end}
VFS = {Include = function() end}
LUA_DIRNAME = "LuaMenu/"
local startBattle
local lobby = {
	AddListener = function(_, name, callback) assert(name == "OnBattleAboutToStart"); startBattle = callback end,
	RemoveListener = function() end,
}
WG.Delay = function(callback) callback() end
WG.LibLobby = {lobby = lobby, localLobby = lobby}
widget = {}
dofile("external/chobby/LuaMenu/widgets/gui_settings_window.lua")
widget:Initialize()
widget:ActivateMenu()
startBattle()
widget:ActivateMenu()
local externalSettings = WG.SettingsWindow.GetSettingsString()
assert(externalSettings:find("MacWindowMode = 1", 1, true))
assert(externalSettings:find("XResolutionWindowed = 900", 1, true))
assert(externalSettings:find("MacRetinaMode = 1", 1, true))
widget:Shutdown()
assert(config.Fullscreen == 1 and config.WindowPosX == 100)
print("PASS: native window mode stays in sync across the lobby and match, and Retina settings persist in the engine")
