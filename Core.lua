-- Create a local "namespace" for our addon
local addonName = "WaypointMover"
local WaypointMover = CreateFrame("Frame")
WaypointMover:Hide() -- This is a logic frame, it doesn't need to be visible

-- Dedicated updater frame: some clients may ignore OnUpdate on hidden frames,
-- so use a separate small frame that remains active for the update loop.
local WaypointMoverUpdater = CreateFrame("Frame")

-- =============================================================================
--[[                        Configuration & Constants                        ]]
-- =============================================================================

-- As per your prompt: pi radians (180 deg) per second
local TURN_RATE_RADIANS_PER_SEC = math.pi

-- How close (in 0-100 map units) we need to be to a waypoint.
-- 1.0 is 1% of the map's width/height. This is a reasonable tolerance.
local WAYPOINT_REACH_TOLERANCE = 1.0

-- How close (in radians) we need to be to the target angle to start moving
-- This prevents "twitching" back and forth. 0.03 rad is about 1.7 degrees.
local FACING_ANGLE_TOLERANCE = 0.03
-- How far off course (in radians) before we completely stop to turn
local STOP_ANGLE_THRESHOLD = 0.5 -- about 30 degrees

-- =============================================================================
--[[                          Addon State Variables                          ]]
-- =============================================================================

local isRunning = false
local waypoints = {}
local currentWaypointIndex = 1
local currentAction = "IDLE" -- "IDLE", "TURNING", "MOVING"
local debugMode = false
-- Throttle OnUpdate frequency (seconds). Increase to run less often.
local UPDATE_INTERVAL = 0.08  -- Reduced from 0.2 for more responsive turning
local updateAccumulator = 0

-- =============================================================================
--[[                           Movement Functions                            ]]
-- =============================================================================
-- These are the HYPOTHETICAL functions. In a real 3.3.5a client,
-- these would be hardware-locked and could not be called from this script.

local function StartTurningLeft()
    if debugMode then print("DEBUG: StartTurningLeft() called") end
    Omagad("TurnRightStop()")
    Omagad("TurnLeftStart()")
end

local function StartTurningRight()
    if debugMode then print("DEBUG: StartTurningRight() called") end
    Omagad("TurnLeftStop()")
    Omagad("TurnRightStart()")
end

local function StartMovingForward()
    if debugMode then print("DEBUG: StartMovingForward() called") end
    Omagad("MoveForwardStart()")
end

local function StopTurning()
    if debugMode then print("DEBUG: StopTurning() called") end
    Omagad("TurnLeftStop()")
    Omagad("TurnRightStop()")
end

local function StopMovingForward()
    if debugMode then print("DEBUG: StopMovingForward() called") end
    Omagad("MoveForwardStop()")
end

local function StopAllMovement()
    if debugMode then print("DEBUG: StopAllMovement() called from state", currentAction) end
    StopMovingForward()
    StopTurning()
    currentAction = "IDLE" -- This is the only place we should set IDLE
end

-- =============================================================================
--[[                               Math Helpers                                ]]
-- =============================================================================

-- Normalizes any angle to the shortest equivalent angle between [-pi, pi]
local function NormalizeAngle(angle)
    return (angle + math.pi) % (2 * math.pi) - math.pi
end

-- =============================================================================
--[[                             Core Update Loop                            ]]
-- =============================================================================

-- This function is the "brain". It runs on every single frame.
local function WaypointMover_OnUpdate(self, elapsed)

    -- Throttle updates: accumulate elapsed and only run logic every UPDATE_INTERVAL
    updateAccumulator = (updateAccumulator or 0) + (elapsed or 0)
    if updateAccumulator < UPDATE_INTERVAL then
        return
    end
    -- consume accumulated time
    local delta = updateAccumulator
    updateAccumulator = 0

    -- If the addon isn't running or we are out of waypoints, do nothing.
    if not isRunning or not waypoints[currentWaypointIndex] then
        if isRunning then
            print("WaypointMover: Path complete.")
            StopAllMovement()
            isRunning = false
        end
        return
    end

    -- 1. GET CURRENT STATE
    -- This is the correct 3.3.5a function. It returns coords from 0.0 to 1.0.
    local x, y = GetPlayerMapPosition("player")

    -- (x==0 and y==0) means "position unknown", e.g., on a transport,
    -- or if you haven't opened your map in this zone yet.
    -- (Exception: Dalaran's center is 0,0, so we check for that)
    if (x == 0 and y == 0) and (GetZoneText() ~= "Dalaran") then
        if isRunning then
            print("WaypointMover: Could not get player position. Stopping.")
            StopAllMovement()
            isRunning = false
        end
        return
    end

    -- Convert to 0-100 scale to match our waypoints
    local mapX, mapY = x * 100, y * 100

    local currentFacing = GetPlayerFacing() -- Radians [0, 2*pi]
    local destination = waypoints[currentWaypointIndex]

    -- If the waypoint was saved in another zone, we can't navigate to it here.
    local currentZone = GetZoneText()
    if destination.zone and destination.zone ~= currentZone then
        print(string.format("WaypointMover: Waypoint #%d is in zone '%s' (you are in '%s'). Stopping.", currentWaypointIndex, destination.zone, currentZone))
        StopAllMovement()
        isRunning = false
        return
    end

    -- 2. CHECK ARRIVAL
    -- All calculations are now in map-coordinate-space
    local distToDest = math.sqrt((destination.x - mapX)^2 + (destination.y - mapY)^2)

    if distToDest < WAYPOINT_REACH_TOLERANCE then
        print("WaypointMover: Reached waypoint #" .. currentWaypointIndex)
        currentWaypointIndex = currentWaypointIndex + 1

        -- Stop moving. The loop will re-evaluate for the *next* waypoint
        -- on the next frame.
        StopAllMovement()
        return
    end

    -- 3. CALCULATE REQUIRED ANGLE
    local deltaY = destination.y - mapY
    local deltaX = destination.x - mapX
    local targetFacing = math.atan2(deltaX, -deltaY)

    if debugMode then
      --  print(string.format("DEBUG: dx=%.2f dy=%.2f mapX=%.2f mapY=%.2f", deltaX, deltaY, mapX, mapY))
      --  print(string.format("DEBUG: currentFacing=%.3f targetFacing=%.3f", currentFacing, targetFacing))
    end

    -- 4. CALCULATE TURN
    -- Find the shortest angle from our current facing to the target facing
    local requiredTurnAngle = NormalizeAngle(targetFacing - currentFacing)
    if debugMode then
        print(string.format("DEBUG: requiredTurnAngle=%.3f distToDest=%.2f", requiredTurnAngle, distToDest))
    end

    -- 5. EXECUTE MOVEMENT (A stricter "Stop, Turn, Go" Logic)

    -- The amount we will turn in this single update frame. We use this to
    -- anticipate the turn and stop turning early to prevent overshooting.
    local predictedTurn = TURN_RATE_RADIANS_PER_SEC * delta

    -- The core decision is based on whether we are facing the target.
    local isFacingTarget = math.abs(requiredTurnAngle) <= FACING_ANGLE_TOLERANCE

    if isFacingTarget then
        -- We are facing the target. We should be moving.

        if currentAction == "TURNING" then
            -- We were turning, now we stop.
            StopTurning()
        end

        if currentAction ~= "MOVING" then
            -- We were not moving, now we start.
            currentAction = "MOVING"
            StartMovingForward()
        end

    else
        -- We are NOT facing the target. We should be turning.

        if currentAction == "MOVING" then
            -- We were moving, now we stop to turn.
            StopMovingForward()
        end

        if currentAction ~= "TURNING" then
            currentAction = "TURNING"
        end

        -- Now, execute the turn with predictive logic.
        if math.abs(requiredTurnAngle) <= predictedTurn then
            -- We are close enough, stop turning and let momentum handle it.
            -- The next frame, isFacingTarget should be true.
            StopTurning()
        else
            -- Keep turning.
            if requiredTurnAngle > 0 then
                StartTurningLeft()
            else
                StartTurningRight()
            end
        end
    end
end

-- =============================================================================
--[[                         Slash Command Handler                         ]]
-- =============================================================================

function WaypointMover_SlashCommand(msg)
    local msg = string.lower(msg or "")

    if msg == "start" then
        if #waypoints == 0 then
            print("WaypointMover: No waypoints to run. Use /wpm add.")
            return
        end
        if isRunning then
            print("WaypointMover: Already running.")
            return
        end
        print("WaypointMover: Starting path.")
        isRunning = true
        currentWaypointIndex = 1

    elseif msg == "stop" then
        if not isRunning then
            print("WaypointMover: Not running.")
            return
        end
        print("WaypointMover: Stopping path.")
        StopAllMovement()
        isRunning = false

    elseif msg == "add" then
        -- This is the fixed part. We get map coords (0.0-1.0)
        local x, y = GetPlayerMapPosition("player")

        if (x == 0 and y == 0) and (GetZoneText() ~= "Dalaran") then
            print("WaypointMover: Could not get player coordinates. Open your map once.")
            return
        end

        -- We store them in the 0-100 scale
        local mapX, mapY = x * 100, y * 100

    table.insert(waypoints, { x = mapX, y = mapY, zone = GetZoneText() })
    print(string.format("WaypointMover: Added waypoint #%d at (%.1f, %.1f) in zone '%s'", #waypoints, mapX, mapY, GetZoneText()))

    elseif msg == "clear" then
        print("WaypointMover: All waypoints cleared.")
        waypoints = {}
        currentWaypointIndex = 1

    elseif msg == "list" then
        if #waypoints == 0 then
            print("WaypointMover: No waypoints saved.")
            return
        end
        print("WaypointMover: Saved Waypoints:")
        for i, data in ipairs(waypoints) do
            print(string.format("  #%d: (%.1f, %.1f)", i, data.x, data.y))
        end

    elseif msg == "status" then
        local onupdate = WaypointMoverUpdater:GetScript("OnUpdate")
        print("WaypointMover status: isRunning=", isRunning, "#waypoints=", #waypoints, "currentIndex=", currentWaypointIndex)
        if onupdate then
            print("OnUpdate is set on updater frame.")
        else
            print("OnUpdate is NOT set on updater frame.")
        end

    elseif msg == "tick" then
        print("Manually invoking OnUpdate (tick)")
    -- call the OnUpdate handler directly (self, elapsed)
    pcall(WaypointMover_OnUpdate, WaypointMoverUpdater, UPDATE_INTERVAL)

    elseif msg == "debug" then
        debugMode = not debugMode
        print("WaypointMover: debug mode set to", debugMode)

    else
        print("--- WaypointMover ---")
        print("/wpm add - Adds current location (map coords).")
        print("/wpm list - Lists all saved waypoints.")
        print("/wpm clear - Clears all waypoints.")
        print("/wpm start - Starts running the path (current zone only).")
    print("/wpm stop - Stops running the path.")
    print("/wpm debug - Toggle debug mode (prints facing/angle info)")
        print("---------------------")
    end
end

-- =============================================================================
--[[                              Event Handler                              ]]
-- =============================================================================

local function WaypointMover_OnEvent(self, event, ...)
    if event == "PLAYER_ENTERING_WORLD" then
            print("WaypointMover Loaded. Type /wpm for commands.")
            -- Start the update loop on the dedicated updater frame (silent)
            WaypointMoverUpdater:SetScript("OnUpdate", WaypointMover_OnUpdate)
    end
end

-- Let's set up OnUpdate right away too, not just on PLAYER_ENTERING_WORLD
    -- Ensure the updater frame has the OnUpdate handler (no debug prints)
    WaypointMoverUpdater:SetScript("OnUpdate", WaypointMover_OnUpdate)

SLASH_WPM1 = "/wpm"
SlashCmdList["WPM"] = WaypointMover_SlashCommand

WaypointMover:RegisterEvent("PLAYER_ENTERING_WORLD")
WaypointMover:SetScript("OnEvent", WaypointMover_OnEvent)
