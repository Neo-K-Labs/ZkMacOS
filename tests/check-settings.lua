-- Run from ZkMacOS with luajit tests/check-settings.lua.
local removedSettings = {"MacRetinaMode", "MacMetalFXSpatial", "MacHDR", "MacGPUSharing",
	"MacDisplayLink", "MacNotchFullscreen", "MacAnnounceChat", "MacAnnounceMarker"}
Spring = {
	Orig = {GetViewSizes = function() return 1488, 813 end},
	GetConfigInt = function(_, fallback) return fallback end,
	Echo = function() end,
	Utilities = {MergeTable = function(first, second)
		local merged = {}
		for key, value in pairs(second) do merged[key] = value end
		for key, value in pairs(first) do merged[key] = value end
		return merged
	end},
}
WG = {}

for _, platform in ipairs({"MacOS", "MacOSX", "Windows", "Linux"}) do
	Platform = {osFamily = platform, gpuVendor = "Test GPU"}
	local config, names, defaults, defaultPreset = dofile((arg[1] or "external/chobby") .. "/LuaMenu/configs/gameConfig/zk/settingsMenu.lua")
	if platform == "MacOS" or platform == "MacOSX" then
		assert(not names.VSync and not defaults.VSync)
		assert(not names.ActiveGraphicsLabel)
		for _, name in ipairs(removedSettings) do
			assert(not names[name] and defaults[name] == nil, name)
			for _, group in ipairs(config) do
				for _, preset in ipairs(group.presets or {}) do assert(preset.settings[name] == nil, name) end
			end
		end
		for _, preset in ipairs(config[1].presets) do assert(not preset.settings.VSync) end
		for _, memory in ipairs({0, 512*1024, 4096*1024}) do
			Platform.gpuMemorySize = memory
			local selected = defaultPreset()
			for key, value in pairs(config[1].presets[3].settings) do
				assert(selected[key] == value, "macOS should default to Low: " .. key)
			end
		end
	else
		assert(names.VSync and defaults.VSync and names.ActiveGraphicsLabel and not names.MacRetinaMode)
		Platform.gpuMemorySize = 4096*1024
		assert(defaultPreset().ShaderDetail == "High")
	end
end

-- A legacy Chobby save must not overwrite values set directly in the engine config.
LCS = {class = function() return setmetatable({}, {__call = function(self) return self end}) end}
LUA_DIRNAME = "LuaMenu/"
VFS = {Include = function() return {}, {}, {}, {}, 1 end}
Platform.osFamily = "MacOS"
local _, names = dofile("external/chobby/LuaMenu/configs/gameConfig/zk/settingsMenu.lua")
dofile("external/chobby/LuaMenu/widgets/chobby/components/configuration.lua")
local configuration = setmetatable({
	gameConfig = {settingsNames = names}, noNaiveConfigOverride = {settingsMenuValues = true},
	channels = {}, game_settings = {}, settingsMenuValues = {}, listeners = {},
}, {__index = Configuration})
local legacyValues = {}
for _, key in ipairs(removedSettings) do
	configuration.game_settings[key] = 0
	configuration.settingsMenuValues[key] = "Off"
	legacyValues[key] = "On"
end
configuration:SetConfigData({settingsMenuValues = legacyValues})
for _, key in ipairs(removedSettings) do
	assert(configuration.game_settings[key] == nil and configuration.settingsMenuValues[key] == nil, key)
end
print("PASS: migrated macOS controls are absent and stale lobby values are cleared")

local keptMaps = {}
local roomMap, gameName = "First Map", ""
local storage = {MacStreamMaps = 1, MacMapCacheMiB = 0, MacMapCacheDays = 0}
local clock = 0
Spring.GetConfigInt = function(key, default) return storage[key] or default end
Spring.GetTimer = function() return clock end
Spring.DiffTimers = function(now, thenTime) return now - thenTime end
Spring.GetGameName = function() return gameName end
WG.BattleRoomWindow = {GetCurrentMap = function() return roomMap end}
VFS.TrimMacMapCache = function(keep) keptMaps[#keptMaps + 1] = keep end
VFS.DownloadArchive = function(name, kind) widget:DownloadQueued(52, name, kind) end
widget = {}
dofile((arg[1] or "external/chobby") .. "/LuaMenu/widgets/api_download_handler.lua")
widget:Update()
assert(keptMaps[1] == "First Map")
WG.DownloadHandler.QueueDownload("Second Map", "map")
widget:Update()
roomMap = "Second Map"
widget:Update()
assert(#keptMaps == 1, "wait for active downloads")
widget:DownloadFinished(52)
widget:Update()
assert(keptMaps[2] == "Second Map")
gameName, roomMap = "Zero-K", nil
widget:Update()
assert(#keptMaps == 2, "avoid pruning during a match")
gameName = ""
widget:Update()
assert(keptMaps[3] == "", "leaving the room clears its protected map")
storage.MacStreamMaps, storage.MacMapCacheMiB = 0, 64
widget:Update()
assert(#keptMaps == 4, "prune after live cache limit changes")
storage.MacMapCacheDays = 30
widget:Update()
assert(#keptMaps == 5, "prune after live cache age changes with a size limit set")
clock = 3599
widget:Update()
assert(#keptMaps == 5, "do not scan the cache every frame")
clock = 3600
widget:Update()
assert(#keptMaps == 6, "check for newly expired maps while the lobby stays open")
storage.MacMapCacheDays = 0
widget:Update()
clock = 7200
widget:Update()
assert(#keptMaps == 7, "zero disables periodic age checks")
print("PASS: map cache follows the active room, download queue, size limit, and age limit")

local steamSettings = {wantAuthenticateWithSteam = false}
function steamSettings:SetConfigValue(key, value) self[key] = value end
local logins, ticket = 0, nil
WG.Chobby = {Configuration = steamSettings}
WG.LibLobby = {lobby = {SetSteamAuthToken = function(_, value) ticket = value end}}
WG.LoginWindowHandler = {TrySimpleSteamLogin = function() logins = logins + 1 end}
WG.Delay = function() end
Platform.osFamily = "MacOS"
widget = {}
dofile((arg[1] or "external/chobby") .. "/LuaMenu/widgets/api_steam_handler.lua")
widget:Initialize()
WG.SteamHandler.SteamOnline("", nil, {}, "Player")
assert(logins == 0 and not steamSettings.canAuthenticateWithSteam)
WG.SteamHandler.SteamOnline("fixture-ticket", nil, {}, "Player")
assert(logins == 1 and ticket == "fixture-ticket" and steamSettings.canAuthenticateWithSteam and steamSettings.wantAuthenticateWithSteam)
print("PASS: Chobby uses a launcher-enabled Steam ticket despite older lobby preferences")
