# Changelog

Player-facing release notes. Add new entries under `## Unreleased`, and rename that heading to the tag when releasing.

## Unreleased

- New option: pick your own color for the timer text. Turn on "Use one text color" and choose a color; it stays yellow until you change it.
- The color options have clearer names: "Always yellow text color" is now "Use one text color", and "Add more colors to the timer" is now "Color by remaining time". Your settings are kept.

## v2.5.8

- With BetterBlizzFrames, your debuff timers now use your BuffTimers formatting too.

## v2.5.7

- BuffTimers now uses much less CPU and memory while updating your buff timers. Thanks to Ironship (Aryo) for this one!

## v2.5.6

- New option: see who cast a buff or debuff in its tooltip.

## v2.5.5

- Hovering the second enchant on a weapon (for example Wizard Oil next to Frostbrand Weapon) now shows the weapon tooltip.

## v2.5.4

- With the replacement buff renderer, weapons that have more than one temporary enchant, such as an imbue and an oil, now show all of them.
- Expiration warnings and hover details use less CPU.

## v2.5.3

- Permanent buffs no longer turn see-through after you recast them.
- Buff icons no longer stay faded when combat or a PvP match starts in the middle of a warning flash.
- Reloading your UI during a PvP match no longer leaves you with Blizzard's buffs until the match ends.

## v2.5.2

- Fixed the replacement buff renderer not being used on Retail 12.1.7.

## v2.5.1

- Updated for Retail 12.1.7.
- No more "Expand your buffs" chat message while your buffs are collapsed.
- With BlizzBuffsFacade installed, your skinned Blizzard buffs now stay visible and clickable.

## v2.5.0

- Added support for BetterBlizzFrames.
- Expiration warnings fade again with the replacement buff renderer.

## v2.4.0

- New replacement buff renderer.
- Temporary weapon enchants keep their spell icons.
- Fixed errors caused by protected weapon enchant frames.
- Removed the background behind the detailed hover time.
- Timers stay yellow in combat when you have that option on.
