#!/usr/bin/env python3
"""The T["Key"] localization lookups that broke AutoQuest and Diagnostics, under Lua 5.1 via lupa.

    python3 .github/release/lookup_checks.py -v
    python3 .github/release/check.py -v

Like the other Lua checks, every case reports itself skipped where ``lupa`` is not installed.
Both modules define ``T`` as the label lookup for every user-facing string. It has to be indexable:
a plain Lua function cannot be indexed, and the resulting error broke the AutoQuest options section
at login. These cases load each module with stubs and call the paths that first read T.
"""

from __future__ import annotations

import unittest

from lua_checks import needs_lua, run_file, runtime

STUBS = """
function()
    local ns = {}
    ns.L = setmetatable({}, { __index = function(_, key) return key end })
    ns.PQ = { GetModule = function() return {} end, db = { profile = {} } }
    ns.DEFAULTS = { profile = {} }
    ns.Const = {}
    ns.Log = { Print = function() end, Debug = function() end, Error = function() end,
               GetCount = function() return 0 end }
    ns.Util = {}
    ns.Compat = { NowMs = function() return 0 end, InCombatLockdown = function() return false end }
    ns.DB = { IsReady = function() return false end }
    ns.QuestLog = { GetCount = function() return 0 end }
    ns.IsModuleWanted = function() return true end
    local sections = {}
    ns.Options = { AddSection = function(key, build) sections[key] = build end,
                   GetValue = function() return nil end, Set = function() end }
    ns._sections = sections
    return ns
end
"""


def stub_namespace(rt):
    # WoW has a global `format`; a bare Lua 5.1 runtime does not.
    rt.execute("format = string.format")
    ns = rt.eval(STUBS)()
    rt.globals().ns = ns
    return ns


@needs_lua
class LocalizedLookups(unittest.TestCase):
    def test_autoquest_options_section_builds(self) -> None:
        rt = runtime()
        ns = stub_namespace(rt)
        run_file(rt, ns, "Quest/AutoQuest.lua")
        result = rt.execute("""
            local m = ns.AutoQuest
            m.OnInitialize()
            local build = ns._sections.AutoQuest
            if type(build) ~= "function" then return "no section" end
            local ok, group = pcall(build)
            if not ok then return "ERROR: " .. tostring(group) end
            return group.name .. " / " .. tostring(group.args.enabled.name)
        """)
        self.assertEqual(result, "AutoQuest / Enable AutoQuest")

    def test_diagnostics_status_lines_build(self) -> None:
        rt = runtime()
        ns = stub_namespace(rt)
        run_file(rt, ns, "UI/Diagnostics.lua")
        result = rt.execute("""
            local ok, lines = pcall(ns.Diagnostics.StatusLines)
            if not ok then return "ERROR: " .. tostring(lines) end
            return tostring(lines[1])
        """)
        self.assertEqual(result, "Database: loading")


if __name__ == "__main__":
    unittest.main()
