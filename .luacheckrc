std = "lua51"
max_line_length = 120
self = false -- methods on the namespace don't always use self
exclude_files = { "Libs/", "TavernaProbe/", "logs/" }
ignore = { "432" } -- closures taking their own self inside methods

-- Globals the addon defines.
globals = {
	"TavernaDB",
	"TavernaCharDB",
	"SlashCmdList",
	"SLASH_TAVERNA1",
	"SLASH_TAVERNA2",
}

-- WoW API used by the addon. Extend as needed.
read_globals = {
	"Ambiguate",
	"C_AddOns",
	"C_ChatInfo",
	"C_DateAndTime",
	"C_GuildInfo",
	"C_PartyInfo",
	"GetRealZoneText",
	"InCombatLockdown",
	"InviteUnit",
	"IsInInstance",
	"PlaySound",
	"SOUNDKIT",
	"UnitExists",
	"UnitIsPlayer",
	"UnitName",
	"C_Timer",
	"ChatFontNormal",
	"GameTooltip",
	"GetGuildInfo",
	"GetGuildRosterInfo",
	"GetNumGuildMembers",
	"GetQuestResetTime",
	"GetServerTime",
	"GetTime",
	"GetUnitName",
	"GuildRoster",
	"IsInGuild",
	"Minimap",
	"RAID_CLASS_COLORS",
	"RegisterAddonMessagePrefix",
	"SendAddonMessage",
	"UIParent",
	"UISpecialFrames",
	"UnitGUID",
	"CreateFrame",
	"GetAddOnMetadata",
	"GetLocale",
	"strjoin",
	"strlower",
	"strsplit",
	"strtrim",
	"tostringall",
}

-- Engine tests run outside the game with spec/run.lua.
files["spec/"] = {
	globals = { "test", "eq", "ok" },
	read_globals = { "arg" },
}
