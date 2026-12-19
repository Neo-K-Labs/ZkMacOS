-- Exercise the bundled lobby with a saved account and no remote server.
local root = "external/chobby/"
local function loadWidget(path)
	widget = {}
	dofile(root .. path)
	widget:Initialize()
	return widget
end

local function noop() end
local function unexpected() error("unexpected remote login or connection") end
local function identity(value) return value end
local function remote()
	return {Connect = unexpected, Login = unexpected, Register = unexpected, Reconnect = unexpected}
end
local skirmish = {}
local delayed, popup, menu, request
LUA_DIRNAME = "LuaMenu/"
LOG = {}
Spring = {MacOffline = true, MacSupportedGame = "Zero-K v1.14.12.5", Log = noop, Echo = noop,
	Utilities = {ShallowCopy = identity, TableEcho = noop, GetEngineVersion = function() return "2026.11.08" end}}
VFS = {
	FileExists = function() return true end,
	LoadFile = function() return "return {class = function() return setmetatable({}, {__call = function(t) return t end}) end}" end,
	Include = function(name)
		if name:match("liblobby_configuration.lua") then return {server = {protocol = "zks"}} end
		if name:match("interface_zerok.lua") then return remote end
		if name:match("interface_skirmish.lua") then return function() return skirmish end end
	end,
	HasArchive = function() return false end,
}
widgetHandler = {RemoveCallIn = noop}
WG = {
	Chobby = {
		InformationPopup = function(message) popup = message end,
		interfaceRoot = {GetMainWindowHandler = function()
			return {SetBackAtMainMenu = function() menu = true end}
		end},
	},
	Delay = function(fn, time) delayed = fn end,
}

loadWidget("libs/liblobby/luamenu/widgets/api_lobby.lua")
lobby = WG.LibLobby.lobby
assert(WG.LibLobby.localLobby == skirmish)
assert(not lobby:Connect() and not lobby:Login() and not lobby:Register() and not lobby:Reconnect())

local widgets = "LuaMenu/widgets/"
dofile(root .. widgets .. "chobby/components/configuration.lua")
local config = setmetatable({
	autoLogin = true, firstLoginEver = true, userName = "saved", password = "saved",
	canAuthenticateWithSteam = true, wantAuthenticateWithSteam = true, steamLinkComplete = true,
	gameConfig = {_defaultGameRapidTag = "zk:stable"}, GetFont = noop, GetButtonFont = noop,
}, {__index = Configuration})
WG.Chobby.Configuration = config
local login = loadWidget(widgets .. "gui_login_window.lua")
login:Update()
assert(not delayed and not WG.LoginWindowHandler.TrySimpleSteamLogin())
WG.LoginWindowHandler.TryLoginMultiplayer()
assert(menu and popup:find("offline") and config.autoLogin and config.password == "saved")

VFS.GetGames = function() return {"Zero-K v1.14.9.8", "Zero-K v1.14.12.4", "Zero-K v1.14.12.12", "Zero-K test"} end
assert(config:GetDefaultGameName() == "Zero-K v1.14.12.4")
VFS.GetGames = function() return {} end
assert(config:GetDefaultGameName() == Spring.MacSupportedGame)
VFS.GetNameFromRapidTag = function() return "Zero-K v1.15.0.0" end
Spring.MacOffline = nil
assert(config:GetDefaultGameName() == "Zero-K v1.15.0.0")
loadWidget("libs/liblobby/luamenu/widgets/api_lobby.lua")
assert(WG.LibLobby.lobby.Connect == unexpected)
Spring.MacOffline = true

local downloads = loadWidget(widgets .. "api_download_handler.lua")
WG.WrapperLoopback = {DownloadFile = function(name, kind) request = kind .. ":" .. name end}
WG.DownloadHandler.MaybeDownloadArchive("Fairyland 1.31", "map", -1)
downloads:Update()
assert(request == "MAP:Fairyland 1.31")

local buttons, frames, started, listed = {}, {}, nil, nil
WG.BUTTON_HEIGHT, WG.TOP_BUTTON_Y = 41, 8
config.GetButtonFont = function() return {GetTextWidth = function(_, text) return #text * 11 end} end
config.gameConfig.link_replays = function() return "https://zero-k.info/Battles" end
local control = {New = function(_, props)
	props.IsEmpty = function() return true end
	props.OnShow, props.OnHide, props.OnResize, props.visible = {}, {}, {}, true
	props.SetVisibility = function(self, visible)
		if self.visible == visible then return end
		self.visible = visible
		for _, handler in ipairs(visible and self.OnShow or self.OnHide) do handler(self) end
	end
	props.SetPos = function(self, x, y) self.x, self.y = x, y end
	props.BringToFront = noop
	if props.OnClick then
		buttons[props.caption] = props.OnClick[1]
		frames[props.caption] = props
	end
	return props
end}
Button, Control, Panel, Label, i18n = control, control, control, control, identity
WG.Chobby.SortableList = function()
	return {Clear = noop, AddItem = function(_, path) listed = path end}
end
loadWidget(widgets .. "api_internet_browser.lua")
WG.WrapperLoopback.OpenUrl = function(url) request = url end
WG.WrapperLoopback.ReadReplayInfo = function(path) request = path end
WG.SteamCoopHandler = {AttemptGameStart = function(kind, game, map, _, _, path)
	assert(kind == "replay" and game == Spring.MacSupportedGame and map == "Fairyland 1.31")
	started = path
end}
VFS.DirList = function() return {"demos/only.sdfz"} end
Spring.OpenMacReplay = noop
loadWidget(widgets .. "gui_replay_handler.lua")
local window = WG.ReplayHandler.GetControl()
window.width, window.height = 580, 500
window.OnParent[1](window)
for _, frame in pairs(frames) do
	if frame.visible then assert(frame.x + frame.width <= window.width - 15) end
end
assert(frames.download.y > WG.TOP_BUTTON_Y)
window.width = 1000
window.OnResize[1]()
assert(frames.download.y == WG.TOP_BUTTON_Y)
assert(request == "demos/only.sdfz")
assert(not frames.more.visible)
local files, seen, count = {}, {}, 0
for i = 1, 101 do files[i] = "demos/" .. i .. ".sdfz" end
VFS.DirList = function() return files end
local readInfo = WG.WrapperLoopback.ReadReplayInfo
WG.WrapperLoopback.ReadReplayInfo = function(path)
	assert(not seen[path])
	seen[path], count = true, count + 1
end
buttons.refresh()
assert(count == 50 and frames.more.visible and frames.more.x + frames.more.width <= window.width - 15)
buttons.more()
assert(count == 100 and frames.more.visible)
buttons.more()
assert(count == 101 and not frames.more.visible)
WG.WrapperLoopback.ReadReplayInfo = readInfo
buttons.download()
assert(request == config.gameConfig.link_replays())
buttons["Browse ZkLib"]()
assert(request == "https://cdn.zklib.nk0.dev/replays/")
WG.BrowserHandler.OpenUrl("https://zero-k.info/account", true)
assert(request == "https://cdn.zklib.nk0.dev/replays/" and popup:find("offline"))
local function pick(result, path)
	Spring.PollMacReplay = function() return result, path end
	buttons["Open Replay…"]()
	delayed()
end
pick("cancel")
assert(not started)
pick("invalid")
assert(popup:find("valid") and not started)
pick("ok", "demos/unreadable.sdfz")
WG.ReplayHandler.ReadReplayInfoDone(request)
assert(popup:find("Couldn’t read") and not started)
for _, offline in ipairs({true, false}) do
	Spring.MacOffline = offline
	started = nil
	pick("ok", "demos/new.sdfz")
	assert(request == "demos/new.sdfz")
	WG.ReplayHandler.ReadReplayInfoDone(request, "old", Spring.MacSupportedGame, "Fairyland 1.31")
	assert(not started and popup:find("requires engine"))
	pick("ok", "demos/new.sdfz")
	WG.ReplayHandler.ReadReplayInfoDone(request, "2026.11.08", Spring.MacSupportedGame, "Fairyland 1.31")
	assert(listed == request and started == request)
end
print("PASS: offline accounts, game selection, map downloads, replay layout, pagination, import and playback")
