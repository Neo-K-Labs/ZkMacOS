-- Run from ZkMacOS with luajit tests/check-display-link-settings.lua.
local config = {MacDisplayLink = 0}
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
assert(options.displayLink.noSave and not options.displayLink.value)
for _, enabled in ipairs({true, false}) do
	options.displayLink.value = enabled
	options.displayLink:OnChange()
	assert(config.MacDisplayLink == (enabled and 1 or 0))
end
print("PASS: in-game display-link toggle persists to engine settings")
