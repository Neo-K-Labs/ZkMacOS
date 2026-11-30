-- Run from ZkMacOS with luajit tests/check-hdr-settings.lua.
local config = {MacHDR = 0}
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
assert(options.hdr.noSave and not options.hdr.value)
for _, enabled in ipairs({true, false}) do
	options.hdr.value = enabled
	options.hdr:OnChange()
	assert(config.MacHDR == (enabled and 1 or 0))
end
print("PASS: in-game hdr toggle persists to engine settings")
