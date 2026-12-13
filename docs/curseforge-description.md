# CurseForge project text

Paste the **Summary** into the short project summary and the **Description** into the
Description editor. This describes released functionality, without fixed database counts that
become stale after a data update.

## Summary

Quest navigation, maps, gathering and community guides for MoP Classic, Classic Era, TBC Anniversary and WoW Forever.

## Description

# PandaQuest

Find your next quest objective, explore your game's world and learn from other players' journeys.
PandaQuest is a quest helper for **Mists of Pandaria Classic, Classic Era,
The Burning Crusade Classic Anniversary and WoW Forever**.

### Installation

Install **PandaQuest** and **PandaQuest Database** (project 1807827) for your client.
The database contains the matching quest, NPC, item and world data. To scan auction prices or track
your own listings, add **PandaQuest Auction** (project 1807835). The auction addon is optional.
For a manual installation, the combined GitHub release includes all three folders.

### In game

- Follow a navigation arrow to quest objectives, turn-ins and available quests, with distance
  and estimated travel time.
- Browse quests, search and filter the database, explore quest chains and view map previews.
- See quest pins on the world map and minimap, with NPC, item and objective tooltips.
- Find gathering nodes with native WoW resource icons, respawn information where measured,
  and advice based on your profession skill.
- Check measured flight times and follow the flight progress bar.
- Read your own profession recipes locally; supported features depend on the game client.
  Archaeology tools are available in MoP Classic.
- Use optional TomTom waypoint integration and QuestieDB gap filling.
- Open PandaQuest with `/pq`, options with `/pq options`, and help with `/pq help`.

### PandaBase — your game's companion website

Visit **[pd.zroot.it](https://pd.zroot.it/)** for quests, NPCs, objects, items, maps,
races, classes and profession information. Choose your game to see its own data.
Community records add quest timings, travel information and gathering discoveries where players
have shared enough evidence. Coverage varies by game; measured results are not invented when
samples are missing. Gear recommendations are currently available for MoP Classic.

WoW Forever uses the live dataset, including data collected during beta. Forever character names
include both parts of the name and are displayed without realms. Public character profiles can
be shared; you control whether your character is public.

### Optional PandaQuest Sync

The separate Sync app discovers WoW installations and synchronizes supported games together.
It uploads recorded gameplay and character snapshots, and downloads community guides into your
already-installed addon. It does not install or update the addon itself: use CurseForge or the
published addon releases for that.

Download the Windows or Linux app and read setup instructions at
**[pd.zroot.it/setup](https://pd.zroot.it/setup)**. Retail and PTR/beta installations may be
recognized, but full addon and website support for those clients is still in progress.

Automatic sync needs the optional **PandaQuest AppHelper** addon alongside PandaQuest. When that
addon is installed, recording is enabled silently and the app syncs with the portal about every
five minutes; `/pq sync` shows the last app sync and its freshness. The helper keeps its own
outbox, so PandaQuest adds no new saved variable for it. **Without AppHelper, nothing syncs at
all** and PandaQuest does not ask about it at login: there is no first-run consent prompt. Players
who used the old opt-in flow can still make the choice explicitly with `/pq consent`.

### Sharing is your choice

PandaQuest works without the website, Sync app or AppHelper. Telemetry stays off unless the
AppHelper addon is installed, and while it is off no telemetry events are recorded and nothing is
uploaded. You can stop recording at any time in Options. The addon writes data locally and cannot
upload anything by itself; an upload requires the separate app and helper.

When recording is on, data can include quest progress, quest-related kills and loot,
gathering locations, travel, flight times, deaths, level-ups, equipment and character/guild
information. See **[the privacy statement](https://pd.zroot.it/privacy)** for details and your
data controls.

### Help improve PandaQuest

Report incorrect quests, NPCs, objects or map locations with the relevant ID and game version.
Feedback, translations and shared gameplay help improve the next release.

- [PandaBase website](https://pd.zroot.it/)
- [Setup and downloads](https://pd.zroot.it/setup)
- [Source and releases](https://github.com/vem882/pandaquest)

PandaQuest is free software under GPLv3 and an unofficial fan project, not affiliated with
or endorsed by Blizzard Entertainment.
