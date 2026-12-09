#!/usr/bin/env python3
"""The descriptor claims of Quest/Objectives.lua, run under Lua 5.1 through lupa.

    python3 .github/release/objectives_checks.py -v    # these alone
    python3 .github/release/check.py -v                # these and everything else

Like the other Lua checks, every case reports itself skipped where ``lupa`` is not installed (the
GitHub-hosted runner). No game client is needed: SelectDescriptors only reads the descriptor lists
and its claim table. What is held down here is the case that broke the Targets.Rebuild thread:

* ordinals count QUEST LOG lines while descriptors come from the DATABASE, so a quest can have more
  objectives of one type than it has descriptors -- the walk back over earlier slots must stop at
  the end of the list instead of indexing a nil descriptor (``descKey(nil)``);
* a descriptor is still claimed at most once when that happens.
"""

from __future__ import annotations

import unittest

from lua_checks import addon_ns, needs_lua, run_file, runtime

FAKE_ADDON = """
function(ns)
    -- Just enough of the addon for Quest/Objectives.lua to load: an AceAddon module table and the
    -- constants it reads at load time. Nothing here needs a client or a database.
    ns.PQ = { GetModule = function(_, name) return {} end }
    ns.Const = {}
end
"""


def load_objectives(rt):
    ns = addon_ns(rt)
    rt.eval(FAKE_ADDON)(ns)
    run_file(rt, ns, "Quest/Objectives.lua")
    rt.globals().ns = ns
    return ns, ns.Objectives


@needs_lua
class DescriptorClaims(unittest.TestCase):
    def setUp(self) -> None:
        self.rt = runtime()
        self.ns, self.objectives = load_objectives(self.rt)

    def test_an_ordinal_past_the_list_does_not_index_a_nil_descriptor(self) -> None:
        # Five event objectives, one area descriptor already claimed by an earlier objective.
        # The backward walk used to run to ordinal - 1 == 4, so slot 2 handed nil to descKey.
        out = self.rt.execute("""
            local byType = { event = { { kind = "area", id = 42, text = "Area" } }, unknown = {} }
            local claimed = { ["area:42"] = true }
            local selected = ns.Objectives.SelectDescriptors(nil, { type = "event", index = 5 }, 5,
                                                             byType, {}, claimed)
            return #selected
        """)
        self.assertEqual(out, 0)

    def test_only_real_descriptors_are_claimed(self) -> None:
        ids = self.rt.execute("""
            local byType = { monster = {
                { kind = "npc", id = 1, text = "One" },
                { kind = "npc", id = 2, text = "Two" },
            }, unknown = {} }
            local claimed, picked = {}, {}
            for ordinal = 1, 6 do
                local objective = { type = "monster", index = ordinal }
                local out = ns.Objectives.SelectDescriptors(nil, objective, ordinal, byType, {},
                                                            claimed)
                picked[#picked + 1] = #out == 0 and "-" or tostring(out[1].id)
            end
            return table.concat(picked, ",")
        """)
        self.assertEqual(ids, "1,2,-,-,-,-")


if __name__ == "__main__":
    unittest.main()
