-- Run from ZkMacOS with luajit tests/check-metalfx-settings.lua.
local config = {MacMetalFXSpatial = 0}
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
assert(options.metalFX.noSave and not options.metalFX.value)
for _, enabled in ipairs({true, false}) do
	options.metalFX.value = enabled
	options.metalFX:OnChange()
	assert(config.MacMetalFXSpatial == (enabled and 1 or 0))
end
print("PASS: in-game metalfx toggle persists to engine settings")
