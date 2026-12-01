-- Database/Overrides/Advisor.lua: placeholder until the portal's data sync writes the real file.
-- The generated file replaces this one byte for byte and carries the same empty shape when the hub
-- has no suggestions, so a fresh checkout loads cleanly with or without shared data.
local _, ns = ...
ns.PQ_ADVISOR = { version = 1, items = {}, quests = {} }
