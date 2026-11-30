-- Run from ZkMacOS with luajit tests/check-notch-settings.lua.
local config = {MacNotchFullscreen = 0}
Platform = {osFamily = "MacOS"}
Spring = {
	GetConfigInt = function(key, fallback) return config[key] == nil and fallback or config[key] end,
	SetConfigInt = function(key, value) config[key] = value end,
}
WG = {}
widgetHandler = {RemoveWidget = function() error("unexpected removal") end}
widget = {}
dofile("external/chobby/macos/game-data/LuaUI/Widgets/gui_macos_display.lua")
widget:Initialize()
assert(options.notch.noSave and not options.notch.value)
for _, enabled in ipairs({true, false}) do
	options.notch.value = enabled
	options.notch:OnChange()
	assert(config.MacNotchFullscreen == (enabled and 1 or 0))
end
print("PASS: in-game notch toggle persists to engine settings")
