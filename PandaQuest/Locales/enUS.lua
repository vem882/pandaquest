-- Locales/enUS.lua: default locale. Keys are the English text; other locales translate every key.
-- Modules append their own keys to this table over time; keep the groups below in sync with fiFI.lua.
local _, ns = ...

local AceLocale = LibStub("AceLocale-3.0")
local L = AceLocale:NewLocale("PandaQuest", "enUS", true, true)
if not L then return end

-- Core / Init
L["PandaQuest %s loaded. Type /pq to open it."] = true
L["Welcome to PandaQuest! The arrow points to your next quest objective. Type /pq to open PandaQuest and its settings."] = true
L["%s is not available yet."] = true
L["Unknown command: %s"] = true
L["Available commands:"] = true
L["/pq - open PandaQuest: every quest, and the Settings button"] = true
L["/pq arrow - toggle the navigation arrow"] = true
L["/pq target [questID|clear] - pin a quest (or show the current target)"] = true
L["/pq next - skip the current target"] = true
L["/pq units meters|yards - distance units"] = true
L["/pq wh [questID] - link to the quest's page on the PandaQuest portal"] = true
L["/pq hide <questID> - hide a quest from the navigator"] = true
L["/pq unhide <questID> - show a hidden quest again"] = true
L["/pq reset - reset arrow position and map pins"] = true
L["/pq debug [0-4|arrow] - log level"] = true
L["/pq dump quest|npc|object|item <id> - print database entry"] = true
L["/pq status - addon status"] = true
L["/pq sync - telemetry and community data status"] = true
L["/pq lang auto|<locale> - interface language"] = true
L["Available languages: %s"] = true
L["Units: %s"] = true
L["meters"] = true
L["yards"] = true
L["Usage: %s"] = true
L["Log level: %d (%s)"] = true
L["Arrow debug: %s"] = true
L["Language: %s (reload the UI to apply everywhere)"] = true
L["Enabled"] = true
L["Disabled"] = true
L["Quest %d hidden."] = true
L["Quest %d is visible again."] = true
L["Current target: %s"] = true
L["No current target."] = true
L["No target found for quest %d."] = true
L["Not found: %s %d"] = true
L["Version %s"] = true
L["Built %s from %s"] = true
L["This is a build from a modified working tree; it is not a release."] = true
L["Database: %s"] = true
L["ready"] = true
L["loading"] = true
L["Quests in log: %d"] = true
L["Targets: %d"] = true
L["Background jobs: %d"] = true
L["Telemetry: %s, sessions stored: %d"] = true
L["Community data: %s"] = true
L["none"] = true
L["Arrow position and pins reset."] = true
L["Profile changed: %s"] = true

-- Action texts, used by Objectives.DescribeTarget
L["Kill %s (%d/%d)"] = true
L["Talk to %s"] = true
L["Loot %s from %s (%d/%d)"] = true
L["Collect %s from %s (%d/%d)"] = true
L["Use %s (%d/%d)"] = true
L["Use %s on %s"] = true
L["Explore %s"] = true
L["Turn in to %s"] = true
L["Pick up quest from %s"] = true
L["Kill %s"] = true
L["Loot %s from %s"] = true

-- Shared UI strings
L["Click: next target"] = true
L["Next: %s"] = true
L["%s complete - turn in to %s (%s)"] = true
L["Community: avg %s"] = true

-- Database
L["Database ready: %d quests, %d NPCs, %d objects, %d items (%d ms)."] = true
L["PandaQuest database not found. Reinstall the addon: the Database/Data files are missing."] = true
L["This PandaQuest database is for %s, but this game is %s. Quest data is off; install PandaQuest for this game."] = true
L["Saved data from %s was set aside, not deleted (%s); this game starts its own."] = true
L["PandaQuest's quest database for %s comes with the game's launch (%s). Until then the arrow, the map pins and the quest list have no data; everything else works."] = true -- luacheck: ignore 631 (localized text)
L["WoW Forever beta data"] = true
L["The community guide in Community.lua was written for %s, not for %s, so it was not loaded. Run the PandaQuest app's sync for this game to get its own guide."] = true -- luacheck: ignore 631 (localized text)
L["quests can still change before the game's launch on 4 November 2026."] = true

-- Nav (arrow, router, TomTom)
L["Arrow locked."] = true
L["Arrow unlocked - drag it to move."] = true
L["Close"] = true
L["Custom target"] = true
L["Distance"] = true
L["ETA"] = true
L["Hide this quest"] = true
L["Lock arrow"] = true
L["Next target"] = true
L["Reset arrow position"] = true
L["Right-click: arrow menu"] = true
L["Send to TomTom"] = true
L["Shift-click: send to TomTom"] = true
L["Show distance in metres"] = true
L["Show distance in yards"] = true
L["Show on map"] = true
L["TomTom is not loaded."] = true
L["Unlock arrow"] = true
L["Link to the quest's page"] = true

-- Nav/Waypoint (in-world waypoints, /way)
L["Waypoints"] = true
L["Waypoint"] = true
L["Ready for turn-in"] = true
L["Quest available"] = true
L["X: %.1f, Y: %.1f"] = true
L["Arrived at %s."] = true
L["Waypoint set: %s"] = true
L["Waypoint cleared."] = true
L["Usage: /way [zone] x y [label]"] = true
L["Coordinates must be between 0 and 100."] = true
L["Unknown zone: %s"] = true
L["Did you mean: %s"] = true
L["You are not on a map with coordinates. Name the zone: /way <zone> x y"] = true
L["Current waypoint: %s"] = true
L["No waypoint."] = true
L["Not possible in combat."] = true
L["Mists of Pandaria Classic gives addons no way to put a marker on a spot in the 3D world."] = true
L["PandaQuest marks the quest NPC itself, over its nameplate, and shows the distance on the arrow."] = true
L["Show waypoints"] = true
L["What to mark"] = true
L["Follow the tracked quest"] = true
L["The quest you track (or else the arrow's target) gets the waypoint: where to hand it in once it is complete."] = true
L["Also mark unfinished objectives"] = true
L["Without this, only hand-ins, quest givers and points you set get a waypoint."] = true
L["Show TomTom's waypoint"] = true
L["With TomTom installed, the waypoint TomTom's arrow follows is shown in PandaQuest's style."] = true
L["What to show"] = true
L["Distance on the arrow"] = true
L["A badge with the distance and the travel time, above the arrow."] = true
L["Pinpoint over the NPC"] = true
L["Up close, the quest and what to do there, framed over the NPC's head with chevrons pointing at it."] = true
L["Pinpoint distance (yards)"] = true
L["Closer than this, the beam gives way to the Pinpoint label."] = true
L["Light beam over the NPC"] = true
L["Further out, a column of light over the NPC's nameplate, drawn only where the nameplate really is: no nameplate, no beam."] = true
L["Beam colour"] = true
L["Remove a /way point when you reach it"] = true
L["Nameplates"] = true
L["Friendly NPC nameplates are off. The Pinpoint label and the beam need them: turn them on here or in the game's options."] = true
L["Friendly NPC nameplates are on. Inside dungeons the game keeps them from addons, so there the arrow carries on alone."] = true
L["Turn on friendly NPC nameplates"] = true
L["Changes the game's setting nameplateShowFriendlyNpcs, only when you press this."] = true
L["Current waypoint"] = true
L["Clear the waypoint"] = true
L["Forgets the point or quest you chose; the waypoint follows the tracked quest again."] = true
L["/way belongs to another addon here (%s), so PandaQuest shows that addon's waypoint where it can."] = true
L["/way [zone] x y [label] sets a waypoint, written the way TomTom writes it."] = true
L["For example /way 35 79, /way Eversong Woods 35.0 79.0 Windrunner Spire or /way #94 35 79. /way clear removes it."] = true

-- Map (pins, tooltips)
L["%d spawns here"] = true
L["Left-click: navigate here"] = true
L["Right-click: more options"] = true
L["Set as target"] = true
L["Hide quest: %s"] = true
L["Portal page: %s"] = true
L["Starts: %s"] = true
L["Turn in: %s"] = true
L["Ends: %s"] = true

-- Map/NodeTooltip
L["Level:"] = true
L["Type:"] = true
L["Skill:"] = true
L["Respawn:"] = true
L["Respawn in:"] = true
L["~%s (%d)"] = true
L["Sightings:"] = true
L["Found by you:"] = true
L["Also here:"] = true
L["Unit"] = true
L["Object"] = true
L["Item"] = true
L["Area"] = true
L["%d Sec"] = true
L["%d Secs"] = true
L["%d Min"] = true
L["%d Mins"] = true
L["%d Hour"] = true
L["%d Hours"] = true

-- Database/Advisor
L["PandaQuest hint: %s"] = true
L["%s · %d,%d"] = true
L[" (%d reports)"] = true

-- UI/Options
L["General"] = true
L["PandaQuest works out of the box. Everything below is optional."] = true
L["Distance units"] = true
L["Metres are shown as '123 m', yards as '135 yd'."] = true
L["Show minimap button"] = true
L["Language"] = true
L["PandaQuest follows your game language; /pq lang overrides it."] = true
L["Arrow"] = true
L["Show the arrow"] = true
L["Hide it to navigate by map pins only."] = true
L["Lock the arrow in place"] = true
L["When unlocked, drag the arrow to move it."] = true
L["Show quest text"] = true
L["Quest name and the action to take under the arrow."] = true
L["Show travel time"] = true
L["Estimated time to the target at your current speed."] = true
L["Show community timings"] = true
L["Average completion time collected from other players, when available."] = true
L["Hide inside instances"] = true
L["The arrow cannot guide you inside a dungeon or raid."] = true
L["Flash on arrival"] = true
L["A short glow when you reach the target."] = true
L["Appearance"] = true
L["Size"] = true
L["Arrow size relative to the default."] = true
L["Opacity"] = true
L["Text size"] = true
L["Reset position"] = true
L["Moves the arrow back to the middle of the screen."] = true
L["Navigation"] = true
L["Target selection"] = true
L["Auto weighs priority and distance; Focused quest follows one quest."] = true
L["Auto"] = true
L["Focused quest"] = true
L["Nearest"] = true
L["Focused quest ID"] = true
L["Used by 'Focused quest'. Empty follows the quest you track in the log."] = true
L["Route to turn-ins"] = true
L["Completed quests are routed back to their quest giver."] = true
L["Route to new quests"] = true
L["Nearby quests you could pick up are added to the route."] = true
L["New quest radius"] = true
L["How far away a pickup may be to be routed to (yards)."] = true
L["Maximum new quests"] = true
L["How many pickups are routed at once."] = true
L["Arrival radius"] = true
L["How close you must get before a target counts as reached (yards)."] = true
L["TomTom"] = true
L["TomTom waypoints"] = true
L["Mirror sends the current target to TomTom as a waypoint."] = true
L["Off"] = true
L["Mirror current target"] = true
L["Map"] = true
L["Show objective pins"] = true
L["Where to go for the quests in your log."] = true
L["Show turn-in pins"] = true
L["Quest givers waiting for a completed quest."] = true
L["Show available quest pins"] = true
L["Quests you could pick up."] = true
L["Show pins on the minimap"] = true
L["Keep distant pins on the minimap edge"] = true
L["Off hides a pin as soon as it leaves the minimap."] = true
L["Merge nearby spawns"] = true
L["One pin for a pack of mobs instead of a dozen."] = true
L["Pin size"] = true
L["Map pin size"] = true
L["Minimap pin size"] = true
-- Map/Pins, Map/Icons
L["Objective dot size"] = true
L["Objectives and gathering nodes are small dots, coloured per quest or per kind; quest givers keep their icons."] = true
L["Maximum minimap pins"] = true
L["When there are more, the ones nearest to you are kept."] = true
L["Minimap edge fade"] = true
L["Pins fade and shrink past this much of the way to the minimap edge. 0 turns it off."] = true
L["Which quests to show"] = true
L["Show low level quests"] = true
L["Quests that are grey for your level."] = true
L["Show repeatable and daily quests"] = true
L["Show dungeon quests"] = true
L["Show raid quests"] = true
L["Show PvP quests"] = true
L["Show pet battle quests"] = true

-- Nodes/Professions
L["Gathering"] = true
L["Ore, herbs, fishing pools, chests and rare spawns, drawn only where you or the community really found one."] = true
L["Show gathering nodes"] = true
L["Turns the whole layer off, whatever the boxes below say."] = true
L["Which nodes"] = true
L["Mining veins"] = true
L["Ore veins. Hidden when your Mining skill is too low, unless you show those too."] = true
L["Herbs"] = true
L["Herb spawns. Hidden when your Herbalism skill is too low, unless you show those too."] = true
L["Fishing pools"] = true
L["Fishing pools on lakes, rivers and the coast."] = true
L["Chests and treasures"] = true
L["Chests and lockboxes in the world; no gathering skill filters these."] = true
L["Rare spawns"] = true
L["Rare creatures, at the places a rare was looted."] = true
L["Which of them you can gather"] = true
L["Only my professions"] = true
L["A profession you have not learned contributes nothing at all."] = true
L["Show possible gathering locations"] = true
L["Show faded database locations for ore, herbs and fishing pools alongside player sightings."] = true
L["Possible location (Wowhead)"] = true
L["Possible location (database)"] = true
L["Show nodes above my skill"] = true
L["Drawn faded. Useful for planning where to level a gathering skill next."] = true
L["Fade nodes and mobs until they respawn"] = true
L["A node you gathered or a mob you killed stays faint until its respawn timer says it is back."] = true

L["Tooltips"] = true
L["Add quest info to tooltips"] = true
L["Shows which quests an NPC or item starts, ends or counts towards."] = true
L["Show quest IDs"] = true
L["Useful when reporting missing data."] = true
L["Show quest rewards"] = true
L["Money, experience and items under a quest you can pick up, on NPCs and map pins."] = true
L["Show NPC titles"] = true
L["The title under an NPC's name on map pins, such as <Innkeeper>."] = true
L["Quest text in the quest browser"] = true
L["What the quest giver says, under the objectives, as the PandaQuest portal read it off Wowhead."] = true
L["Reward items and money in the quest browser"] = true
L["What a quest gives besides experience, as the PandaQuest portal read it off Wowhead."] = true
L["Tracker"] = true
L["PandaQuest does not replace the Blizzard quest tracker; it only adds to it."] = true
L["Enhance the Blizzard tracker"] = true
L["Show distance on tracked quests"] = true
L["Notifications"] = true
L["Show notifications"] = true
L["A short message in the middle of the screen."] = true
L["Quest complete and turned in"] = true
L["Next objective"] = true
L["Play a sound"] = true
L["Preview"] = true
L["PandaQuest is ready."] = true
L["Synchronisation (optional)"] = true
L["Optional. PandaQuest works fully without it, and never uploads anything itself."] = true
L["Record quest data"] = true
L["Record movement breadcrumbs"] = true
L["Occasional position samples that improve community routes."] = true
L["Breadcrumb interval (seconds)"] = true
L["Sessions to keep"] = true
L["Events per session"] = true
L["Advanced"] = true
L["Log level"] = true
L["How much PandaQuest prints to chat."] = true
L["Errors"] = true
L["Warnings"] = true
L["Info"] = true
L["Debug"] = true
L["Trace"] = true
L["Arrow debug output"] = true
L["Prints the bearing values used by the arrow."] = true
L["Redraw map pins"] = true
L["Print status to chat"] = true
L["Profiles"] = true
L["Options are not available; use /pq help for chat commands."] = true

-- UI (minimap button, tracker, notifications, Wowhead)
L["Distance unknown"] = true
L["Left-click: browse all quests"] = true
L["Right-click: open options"] = true
L["Press Ctrl+C to copy the link:"] = true
L["Navigate to this quest"] = true
L["the quest giver"] = true
L["unknown distance"] = true
L["%s complete"] = true
L["Turned in: %s"] = true

-- Sync (telemetry, community data)
L["Telemetry: %s"] = true
L["Events recorded this session: %d (%d dropped)"] = true
L["Sessions stored: %d, waiting for upload: %d"] = true
L["Last upload confirmed: %s"] = true
L["never"] = true
L["Nothing is recorded while telemetry is off. Re-enable it in /pq options."] = true
L["No community data yet."] = true
L["Community data from %s"] = true
L["Last gear snapshot: %s"] = true
L["Gear snapshots: off."] = true

-- Sync / Consent
L["/pq consent - ask the data sharing question again"] = true
L["PandaQuest can send what you do while questing to the community hub."] = true
L["That means the quests you accept and finish, what you kill and loot, where you die, and your map position with the time."] = true
L["It builds the shared quest routes. It is off until you say yes, and you can stop and delete it whenever you like."] = true
L["PandaQuest can share your quest data to build the community routes."] = true
L["It is off. Turn it on in /pq options if you want to take part."] = true
L["Share my quest data"] = true
L["No thanks"] = true
L["Thank you. PandaQuest will share your quest data. Turn it off any time with /pq sync."] = true
L["Nothing will be collected. Turn it on any time in /pq options."] = true

L["No scan is running."] = true
-- Professions: the recipe scan, its refusals and the options section
L["/pq scan professions - read the open profession window"] = true
L["/pq scan archaeology - read your archaeology window"] = true
L["/pq digsite - show the dig site bar so you can move it"] = true
L["A profession scan is already running."] = true
L["Open a profession window first, then type /pq scan professions."] = true
L["This client does not offer the recipe list PandaQuest reads."] = true
L["That window is another player's recipe book, opened from a link. PandaQuest does not record it."] = true
L["This profession window lists no recipes."] = true
L["The profession list has not arrived from the server yet. Try again in a moment."] = true
L["Nothing was saved: not one recipe in this window could be read whole."] = true
L["The profession window changed while it was being read. Nothing was saved."] = true
L["The window was read short, so the recipe book you already have was kept."] = true
L["Profession scan cancelled: the window was closed."] = true
L["Profession scan stopped. Nothing was saved."] = true
L["PandaQuest will not touch your profession window: it cannot put %s back the way you left it."] = true
L["PandaQuest could not put your profession window back exactly as you left it."] = true
L["Profession scan finished: %s %d/%d, %d recipes in %s."] = true
L["%d recipes were left out because the game had not finished loading them. Open the window again to finish them."] = true
L["The scan stopped at %d recipes to keep the saved file small."] = true
L["Last scan of %s (%d/%d): %d recipes, %s ago."] = true
L["No profession has been scanned on this character yet."] = true
L["Professions"] = true
L["PandaQuest reads an open profession window once and puts your filters and collapsed categories back."] = true
L["Read my recipes when I open a profession"] = true
L["The recipes, their reagents and how hard each is for this character. Never a book opened from a link."] = true

-- Flight master
L["Flight time:"] = true
L["~%s (%d flight)"] = true
L["~%s (%d flights)"] = true
L["~%s left (%d flights)"] = true
L["%s in the air"] = true
L["Flight progress"] = true
L["The flight bar is switched off in /pq options."] = true
L["The flight bar is locked. Unlock it in /pq options to move it."] = true
L["Drag the flight bar where you want it. It hides itself again in a moment."] = true
L["/pq flight - show the flight bar so you can drag it"] = true
L["Flight master"] = true
L["PandaQuest times your own flights and shows what it measured. A route you have never flown shows nothing at all."] = true
L["Show the flight time at the flight master"] = true
L["One line in the destination's tooltip, with how many of your own flights it rests on."] = true
L["Show the progress bar while flying"] = true
L["Progress and remaining time once the route has been flown twice; before that, only the time in the air."] = true
L["Times your own flights; until a route is flown twice, uses the portal's times (all players' or estimated)."] = true
L["Progress, remaining time and arrival time. Marked estimated when nobody has measured the route."] = true
L["One line in the destination's tooltip: the expected flight time and what it rests on."] = true
L["%s left"] = true
L["~%s left (estimated)"] = true
L["Arrives at %s"] = true
L["(estimated)"] = true
L["%s (%d flights, all players)"] = true
L["~%s (estimated)"] = true
-- Archaeology
L["This client does not offer the archaeology data PandaQuest reads."] = true
L["This character has no archaeology races to read yet."] = true
L["Your artifact history has not arrived yet, so the archaeology PandaQuest already had was kept."] = true
L["No archaeology has been read on this character yet."] = true
L["Archaeology %d/%d: %d races, %d artifacts, read %s ago."] = true
L["Archaeology %d: %d races, %d artifacts, read %s ago."] = true
L["Archaeology: %d races, %d artifacts, read %s ago."] = true
L["Archaeology read: %d races, %d artifacts."] = true
L["The server has not sent your artifact history, so completion counts were left out."] = true
L["Archaeology"] = true
L["Mists never shipped a dig site progress bar. PandaQuest draws one from the events the game already sends."] = true
L["Read my archaeology when I open the window"] = true
L["Your races, their keystone, your fragments and the artifacts you have. Only this character's own."] = true
L["Dig site progress bar"] = true
L["Show the dig site progress bar"] = true
L["Appears when you survey and hides when you leave the dig site."] = true
L["Lock the bar in place"] = true
L["Unlocked, it can be dragged with the left mouse button."] = true
L["Bar size"] = true
L["Show me where it is"] = true
L["Puts an empty bar on screen for a moment so you can find it, and drag it when it is unlocked."] = true
L["Reset bar position"] = true
L["Dig site progress"] = true
L["Dig site complete"] = true
L["This client draws its own dig site progress bar."] = true
L["The dig site bar is switched off in /pq options."] = true
L["Drag the dig site bar where you want it. It hides itself again in a moment."] = true
L["The dig site bar is locked. Unlock it in /pq options to move it."] = true

-- The locale table is shared by every module: ns.L
ns.L = AceLocale:GetLocale("PandaQuest")

-- Database/QuestieDB (the optional QuestieDB addon)
L["Quest database source"] = true
L["Uses the QuestieDB addon, if it is installed and enabled, to complete PandaQuest's own database. Takes effect after /reload."] = true
L["PandaQuest only"] = true
L["Fill gaps from QuestieDB"] = true
L["QuestieDB values first"] = true
L["QuestieDB: %s"] = true
L["QuestieDB: %s (%d entries added, %d refreshed)"] = true
L["not used (off)"] = true
L["not installed"] = true
L["cannot be used (%s)"] = true
L["not read yet"] = true

-- Quest browser (UI/QuestBrowser.lua)
L["/pq quests [questID] - browse every quest in the database"] = true
L["Name"] = true
L["Level"] = true
L["to"] = true
L["My level"] = true
L["My side"] = true
L["Alliance"] = true
L["Horde"] = true
L["Both"] = true
L["both factions"] = true
L["Dungeon"] = true
L["Raid"] = true
L["Group"] = true
L["PvP"] = true
L["Daily"] = true
L["Event"] = true
L["Reset"] = true
L["All quests"] = true
L["%d quests"] = true
L["No quest matches these filters."] = true
L["Reading the quest database..."] = true
L["Quest"] = true
L["Zone"] = true
L["Req."] = true
L["XP"] = true
L["A level %d quest for %s, from level %d."] = true
L["%d experience"] = true
L["Not in the database."] = true
L["requires level"] = true
L["Yes"] = true
L["No"] = true
L["No location is known for this quest."] = true
L["Navigating to: %s"] = true
L["Start"] = true
L["End"] = true
L["Difficulty"] = true
L["Side"] = true
L["Shareable"] = true
L["Quest ID"] = true
L["Rewards"] = true
L["You will receive:"] = true
L["Choose one of:"] = true
L["one of %d items"] = true
L["Item %d"] = true
L["%d XP"] = true
L["Reward: %s"] = true
L["Navigate"] = true
L["Pick a quest from the list to see its page."] = true
L["Categories"] = true
L["Loosen a filter, or press Reset."] = true
L["Quests"] = true
L["Shift-click: toggle the arrow"] = true
L["This is a beta build: new features are not yet confirmed in the game."] = true

-- Minimap button and broker text (UI/MinimapButton.lua)
L["%d tracked quest"] = true
L["%d tracked quests"] = true
L["Flying to %s"] = true
L["Flying"] = true
L["Last sync with the PandaQuest site: %s"] = true
L["Lock the minimap button"] = true
L["A locked button cannot be dragged around the minimap."] = true
L["Show in the add-on compartment"] = true
L["Adds PandaQuest to the add-on list under the minimap."] = true

-- Motion (UI/Motion.lua)
L["Animations"] = true
L["Windows fade and settle, messages slide in, bars glide. Switch it off for a calmer interface."] = true
L["Turn all interface motion on or off."] = true
L["Animation speed"] = true
L["1 is normal; 2 is twice as fast, 0.5 half as fast."] = true

-- Options: language, tools
L["Open the quest browser"] = true
L["Browse every quest in the database, with a page and a map for each."] = true
L["Choose the language of PandaQuest's texts. Automatic follows the game's language."] = true
L["Automatic (game language)"] = true
L["Reload the interface"] = true
L["Reloads the game's interface so a changed language applies everywhere."] = true
L["Tools"] = true
L["Everything the chat commands do, as buttons. Nothing here needs a command."] = true
L["Skip the current target"] = true
L["Moves the arrow on to the next target."] = true
L["Stop following the pinned quest"] = true
L["Clears the quest pinned with the focus setting or the map's right-click menu."] = true
L["Reset arrow position and map pins"] = true
L["Link to the current target's page"] = true
L["%d quests are hidden from the navigator."] = true
L["Show all hidden quests again"] = true
L["Reading windows"] = true
L["Read my professions now"] = true
L["Open the profession window first."] = true
L["Read my archaeology now"] = true
L["Open the archaeology window first."] = true
L["Show synchronisation status"] = true
L["Ask the data sharing question"] = true

-- The quest browser: scaling quests, reputation, the portal link (UI/QuestBrowser.lua)
L["Scales"] = true
L["A quest that scales with your level, for %s, from level %d."] = true
L["faction %d"] = true
L["PandaQuest link"] = true

-- Modules (Core/Const.lua, Core/Init.lua, UI/Options.lua): the AceAddon modules a player may switch off
L["/pq config [section] [option] [value] - change any setting from chat"] = true
L["That part of PandaQuest is switched off in the options, under Modules."] = true
L["Modules"] = true
L["Switch a part of PandaQuest off completely: it stops listening to the game and shows nothing. The parts not listed here always run."] = true
L["Navigation arrow"] = true
L["The arrow that points to your next quest objective."] = true
L["Map and minimap pins"] = true
L["Quest pins and gathering nodes on the world map and the minimap."] = true
L["Quest info in tooltips"] = true
L["Which quests an NPC or an item belongs to, on its tooltip."] = true
L["Respawn timers"] = true
L["Times how long mobs and nodes take to come back, and fades them until they do."] = true
L["Gathering nodes"] = true
L["Ore, herbs, fishing pools, chests and rare spawns on the maps."] = true
L["Quest tracker additions"] = true
L["Distances and target buttons in the Blizzard quest tracker."] = true
L["The short messages in the middle of the screen."] = true
L["The archaeology bar that fills while you survey a dig site."] = true
L["Recipe reader"] = true
L["Reads your recipes when you open a profession window."] = true
L["Archaeology reader"] = true
L["Reads your archaeology races and artifacts when you open the archaeology window."] = true
L["Quest data recording"] = true
L["Records quest data for the community routes, once you have agreed to share it."] = true
L["Gear recording"] = true
L["Records your gear for the PandaQuest portal, together with the quest data."] = true

-- /pq opens the quest browser (Core/Init.lua)
L["/pq opens PandaQuest; everything else is in its Settings."] = true
L["/pq options - open the settings"] = true
L["/pq help all - every command"] = true

-- The quest browser: the Settings button and what can be done with one quest (UI/QuestBrowser.lua)
L["Show in the navigator"] = true
L["Hide from the navigator"] = true
L["The arrow and the map pins follow this quest."] = true
L["A hidden quest is left out of the arrow's route and the map pins. Settings > Hidden quests lists them."] = true
L["Opens the world map where this quest starts."] = true
L["The quest's page on the PandaQuest portal, to copy into your browser."] = true
L["Settings"] = true
L["Every PandaQuest setting: modules, arrow, map, tooltips, sync and privacy, language and more."] = true

-- Options: what used to be a chat command only (UI/Options.lua)
L["The arrow, the flight bar and the dig site bar are back where they started."] = true
L["No quest is hidden from the navigator."] = true
L["Modules switched on: %d of %d"] = true
L["Every chat command still works, for macros. None of them is needed: everything is in these settings."] = true
L["Synchronisation and privacy"] = true
L["Recorded when on: quests accepted and finished, objective progress, where on the map, your level, your guild name and rank, and how long it took."] = true
L["Per character. Never chat, never other players' names. It stays on your computer unless you upload it with the PandaQuest app."] = true
L["Moving frames"] = true
L["The arrow, the flight bar and the dig site bar can be dragged where you want them while they are unlocked."] = true
L["Unlock frames to move them"] = true
L["Unlocks the arrow, the flight bar and the dig site bar, and shows the two bars for a moment so you can find them."] = true
L["Reset positions"] = true
L["Puts the arrow, the flight bar and the dig site bar back where they started."] = true
L["Hidden quests"] = true
L["Hidden quest"] = true
L["A hidden quest is left out of the arrow's route and the map pins."] = true
L["Show this quest again"] = true
L["Status"] = true
L["Refresh"] = true
L["Database entry"] = true
L["Kind"] = true
L["ID"] = true
L["Print the entry to chat"] = true
L["Chat commands"] = true

-- The main window (UI/MainWindow.lua)
L["Options"] = true
L["About & Help"] = true
L["Performance"] = true
L["Search: %s"] = true
L["No setting matches."] = true
L["Search all settings"] = true
L["Reset Settings"] = true
L["%s: %d settings back to their defaults."] = true
L["Reset every setting in %s to its default?"] = true

-- The main window's pages and categories (UI/Options.lua)
L["Last upload the portal confirmed: %s"] = true
L["No upload confirmed by the portal yet."] = true
L["Sessions waiting to be uploaded: %d"] = true
L["Database: %s, built %s"] = true
L["%d quests, %d NPCs, %d objects, %d items"] = true
L["This client does not report addon memory."] = true
L["Memory: %.1f MB"] = true
L["%s: %s - %d events, %d messages, %d timers, %d buckets"] = true
L["on"] = true
L["off"] = true
L["Modules running: %d of %d"] = true
L["Highlights from recent versions. See changelog.txt in the addon's folder for the full list."] = true
L["Map & Minimap"] = true
L["Flight"] = true
L["Professions & Gathering"] = true
L["Sync & Privacy"] = true
L["Language & Units"] = true
L["Release notes"] = true
L["Other"] = true
L["Synchronisation"] = true
L["Database"] = true
L["PandaQuest is a quest helper and navigator for Mists of Pandaria Classic, Classic Era, TBC Anniversary, and WoW Forever."] = true
L["An arrow to your next objective, quest pins on the map and minimap, gathering nodes with respawn timers."] = true
L["Flight times, archaeology and profession tools, and a page for every quest."] = true
L["Type /pq to open this window. Quests lists every quest in the database; Options holds every setting."] = true
L["Everything works without any of them."] = true
L["The PandaQuest portal"] = true
L["Quest pages, routes, the community data and the bug tracker are at https://pd.zroot.it"] = true
L["Copy the portal's address"] = true
L["Credits and licences"] = true
L["PandaQuest is free software under the GNU General Public License v3."] = true
L["The quest databases use data from Questie (GPLv3)."] = true
L["Embedded libraries keep their own licences: Ace3, LibStub, CallbackHandler, LibDataBroker, LibDBIcon, HereBeDragons."] = true
L["Inspired by Questie, pfQuest and TomTom; no code of theirs is copied."] = true
L["Commands"] = true
L["Show the chat commands"] = true
L["Every chat command still works, for macros. None of them is needed."] = true
L["What PandaQuest costs right now. Nothing here measures CPU: that would need the game's script profiling."] = true
L["Modules, events and timers"] = true
L["Window"] = true
L["Window size"] = true
L["The size of the PandaQuest window, on top of the game's own UI scale."] = true
L["Reset the window"] = true
L["Puts the PandaQuest window back in the middle of the screen at its first size."] = true

-- Quest mobs on nameplates and tooltips (Quest/QuestMobs.lua)
L["Quest mobs"] = true
L["Marks the NPCs your unfinished quests need you to kill, on their nameplates and tooltips."] = true
L["Turn on enemy nameplates (V) to see the marks."] = true
L["Mark quest mobs"] = true
L["Icon"] = true
L["Quest mark (!)"] = true
L["Crossed swords"] = true
L["PandaQuest's kill pin"] = true
L["Make kill and loot targets glow"] = true
L["A soft halo around the mark on NPCs and objects your quests need you to kill or loot."] = true
L["Tint the health bar"] = true
L["A gold wash over the nameplate's health bar, with Blizzard's own nameplates."] = true
L["Show the quest on the tooltip"] = true
L["Quest: %s (%d/%d)"] = true
L["Quest: %s"] = true
L["Quest: %s (talk to)"] = true
L["Turn in: %s"] = true
L["Quest available: %s"] = true
L["Mark NPCs to talk to"] = true
L["Mark where quests are turned in (?)"] = true
L["Mark quest givers with a quest for you (!)"] = true
L["Quest givers and turn-ins are friendly NPCs: their marks need friendly nameplates (Shift-V)."] = true

-- A TOC the game read before an update (Core/Init.lua, CheckLoadedFiles)
L["PandaQuest was updated while the game was running, and the game still uses the old file list: %s did not load. Quit World of Warcraft completely and start it again; /reload is not enough."] = true -- luacheck: ignore 631 (localized text)

-- Where an item comes from (Map/Tooltips.lua) and quest chains (Quest/Catalog.lua, UI/QuestBrowser.lua)
L["Show where items come from"] = true
L["On item tooltips: the creatures that drop it, where it is found and who sells it."] = true
L["Drops from: %s"] = true
L["Found in: %s"] = true
L["Comes out of: %s"] = true
L["Sold by: %s"] = true
L["%s and %d more"] = true
L["Chain"] = true
L["Quest chain"] = true
L["Step %d of %d"] = true
L["%s, then: %s"] = true
L["%s, the last one"] = true
L["%s (this quest)"] = true
L["Not part of a chain."] = true
L["Click: the next step. Right-click: the step before."] = true

-- Gathering skill advice
L["Your skill / required:"] = true
L["Gathering:"] = true
L["Profession not learned"] = true
L["Skill-up chance unknown"] = true
L["Requires more skill"] = true
L["Skill cap reached"] = true
L["Good for skill-ups (estimate)"] = true
L["Possible skill-up (estimate)"] = true
L["Low skill-up chance (estimate)"] = true
L["No skill-up expected"] = true

L["Recommend a quest"] = true



L["Copy a trace export"] = true

L["Objective icon size"] = true

L["Change the size of quest objective icons."] = true

L["Community objective observation"] = true


L["%d new prices in this batch. %d queued for Sync after logout or reload."] = true
L["Find next"] = true

-- Accessibility, objective halos and flight confidence (0.2.894)
L["Loot for: %s"] = true
L["Larger quest marks"] = true
L["Draw the marks on nameplates 30 percent larger."] = true
L["Mark role with a letter too"] = true
L["Adds K, L, T, A or ? under a mark so its role does not depend on colour alone."] = true
L["Show only the current objective"] = true
L["With the arrow pointing at an objective, only that objective's pins are drawn."] = true
L["Objective halos"] = true
L["Kill, loot and gathering targets carry a soft halo. The colour says which is which."] = true
L["Halo strength"] = true
L["How bright the halo is. 0 turns it off."] = true
L["Halo pulse"] = true
L["Seconds for one gentle breath. 0 keeps the halo steady."] = true
L["(measured)"] = true
L["Measured (%d flights)"] = true
L["All players (%d flights)"] = true
L["One flight of mine"] = true
L["Estimated from the flight path"] = true
L["Estimated from the distance"] = true
L["Spell out measurement confidence"] = true
L["Adds a second tooltip line saying whether the time was measured or estimated, and labels a measured arrival clock."] = true
