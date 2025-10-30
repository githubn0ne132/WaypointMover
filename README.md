# WaypointMover

WaypointMover is a World of Warcraft addon designed to automate character movement based on a series of pre-defined waypoints.

## Requirements

This addon requires the presence of an external wrapper function called `Omagad` to function correctly. This wrapper allows the addon to call protected Lua functions for movement.

## Installation

1. Download the `WaypointMover` folder.
2. Place the folder into your `World of Warcraft/_classic_/Interface/AddOns` directory.
3. Restart World of Warcraft.

## Usage

The addon is controlled via slash commands.

- `/wpm add` - Adds your current location as a waypoint.
- `/wpm list` - Lists all saved waypoints.
- `/wpm clear` - Clears all saved waypoints.
- `/wpm start` - Starts moving your character along the saved waypoints.
- `/wpm stop` - Stops your character's movement.
- `/wpm debug` - Toggles debug mode, which prints detailed information to the chat window.
