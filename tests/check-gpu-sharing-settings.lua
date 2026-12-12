-- Run from ZkMacOS with luajit tests/check-gpu-sharing-settings.lua.
local config = {MacGPUSharing = 0}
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
assert(options.gpuSharing.name == "Neo renderer")
assert(options.gpuSharing.noSave and not options.gpuSharing.value)
for _, enabled in ipairs({true, false}) do
	options.gpuSharing.value = enabled
	options.gpuSharing:OnChange()
	assert(config.MacGPUSharing == (enabled and 1 or 0))
end
print("PASS: in-game Neo renderer toggle persists to engine settings")
