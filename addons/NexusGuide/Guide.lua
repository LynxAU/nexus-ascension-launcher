-- Side-effect free. The only inputs are the itinerary, public quest log
-- snapshots and a character's preferences. No server or movement calls.
NexusGuideLogic = {}
local G, book = NexusGuideLogic, NexusGuideBook
local function state(log, id)
    return log[id] and log[id].state or 0
end
local function open(n) return n == 1 or n == 2 or n == 4 end
local function known(n) return open(n) or n == 3 end

function G.chapters(side)
    local out = {}
    for _,ch in ipairs(book.chapters) do
        if ch.side == side then out[#out+1] = ch end
    end
    return out
end

-- An actually accepted variant wins over any race or arrival heuristic.
function G.steps(ch, log, race)
    local choices, scores, out = {}, {}, {}
    for _,s in ipairs(ch.steps) do
        if s.choice then
            local score = 0
            if known(state(log, s.id)) then score = 4
            elseif s.after and state(log, s.after) == 3 then score = 3
            elseif (s.race and race == s.race) or (s.excludeRace and race ~= s.excludeRace) then score = 2
            elseif s.default then score = 1 end
            if score > (scores[s.choice] or -1) then
                choices[s.choice], scores[s.choice] = s, score
            end
        end
    end
    for _,s in ipairs(ch.steps) do
        if (s.choice and choices[s.choice] == s)
            or (not s.choice and (not s.race or s.race == race or known(state(log,s.id)))) then
            out[#out+1] = s
        end
    end
    return out
end

-- Prefer real work to a suggested level band. Completed-only history is
-- useful for continuing a chain, but must not select long-finished chapters.
function G.route(p, pref, log)
    local pinned = book.byKey[pref.pin]
    if pinned and pinned.side == p.side then return pinned end
    local best, high
    for _,ch in ipairs(G.chapters(p.side)) do
        local steps, active, finished = G.steps(ch, log, p.race), false, 0
        for i,s in ipairs(steps) do
            local st = state(log, s.id)
            if open(st) and not pref.skip[s.id] then active = true end
            if st == 3 then finished = i end
        end
        local here = ch.zone == p.zone
        local level = tonumber(ch.levels:match("^%d+"))
        local merit
        if active then merit = 100
        elseif ch.key == pref.last and finished < #steps and #(pref.history or {}) > 0
            and book.byQuest[pref.history[#pref.history]] == ch.key then merit = 55
        elseif finished > 0 and finished < #steps and p.level <= level + 3 then merit = 40
        elseif here and finished == 0 and level <= p.level then merit = 20
        elseif p.level <= 2 and ch.key == "virtuality-"..p.side then merit = 10 end
        if merit then
            merit = merit + (here and 15 or 0) + (ch.key == p.recent and 8 or 0)
                    - math.min(7, math.abs(level - p.level))
            if not high or merit > high then best, high = ch, merit end
        end
    end
    if high and high>=90 then return best end
    -- When a starter completes across a world change, keep the handoff
    -- available until we see the first quest in the new hub.
    local last = book.byKey[pref.last]
    local nextChapter = last and book.byKey[last.onward]
    if nextChapter and nextChapter.side == p.side and state(log, last.steps[#last.steps].id) == 3
        and not known(state(log, nextChapter.steps[#nextChapter.steps].id)) then
        return nextChapter
    end
    if best then return best end
    if last and last.side==p.side and state(log,last.steps[#last.steps].id)==3 then return last end
end

-- Choose the first unfinished required task by the client's own index.
-- Keep that exact index (including 0) for the built-in direction arrow.
function G.objective(list)
    local best
    for _,o in pairs(list or {}) do
        if o.nIndex and (not o.nNeeded or o.nNeeded <= 0 or (o.nCompleted or 0) < o.nNeeded) then
            local priority = o.bIsRequired == false and 1 or 0
            if not best or priority < best.priority or priority == best.priority and o.nIndex < best.index then
                best = {index=o.nIndex, text=o.strDescription, priority=priority,
                        have=o.nCompleted or 0, need=o.nNeeded or 0}
            end
        end
    end
    return best
end

-- GetMapRegions returns a dense list in objective order. It has no objective
-- IDs and may include several locations for one goal. Never use nIndex as
-- an array key: it is zero-based and completed objectives drop out.
function G.destination(regions, goals, index, world, pos)
    if not regions or not pos or not world or world==0 then return end
    local active,rank=0,1
    if index~=nil then
        for _,o in pairs(goals or {}) do
            if o.nIndex and not o.bIsReward and (o.nCompleted or 0)<(o.nNeeded or 0) then
                active=active+1
                if o.nIndex<index then rank=rank+1 end
            end
        end
    end
    if active>1 and #regions~=active then return end
    local best,dist
    for i,r in ipairs(regions) do
        local p=r.tIndicator
        if (active<=1 or i==rank) and r.nWorldId==world and p and p.x and p.z then
            local d=(p.x-pos.x)^2+(p.z-pos.z)^2
            if not dist or d<dist then best,dist=p,d end
        end
    end
    return best
end

-- In the XZ plane, looking north (-Z) puts east (+X) on screen right.
function G.bearing(pos, target, forward)
    local x,z=target.x-pos.x,target.z-pos.z
    local distance=math.sqrt(x*x+z*z)
    local metres=math.floor(distance+0.5)
    if distance<1 or not forward then return metres end
    local fx,fz=forward.x,forward.z
    local scale=distance*math.sqrt(fx*fx+fz*fz)
    if scale>0 then return metres,(z*fx-x*fz)/scale,-(x*fx+z*fz)/scale end
    return metres
end

function G.plan(ch, p, pref, log)
    local rows = G.steps(ch,log,p.race)
    local r = {chapter=ch, rows=rows, total=#rows, done=0, skipped=0, queue={}}
    local firstOpen, lastDone, parents = nil, 0, {}
    for i,s in ipairs(rows) do
        local st = state(log,s.id)
        if open(st) and not firstOpen then firstOpen = i end
        if st == 3 then lastDone, r.done = i, r.done+1
        elseif pref.skip[s.id] then r.skipped = r.skipped+1 end
        if s.parent and st ~= 3 and not pref.skip[s.id] then parents[s.parent] = true end
    end
    -- A mid-chain join does not confer any credit for earlier, unknown IDs.
    local start = firstOpen or lastDone+1
    if pref.focus then
        for i,s in ipairs(rows) do
            if s.id==pref.focus and state(log,s.id)~=3 and not pref.skip[s.id] then
                start=i
                break
            end
        end
    end
    for i,s in ipairs(rows) do
        local st = state(log,s.id)
        local bypass = s.bypass and known(state(log,s.bypass)) and not open(st)
        local waiting = st == 1 and parents[s.id]
        local childDone = s.parent and state(log,s.parent) == 3 and not open(st)
        if i >= start and not waiting and not childDone and not bypass and st ~= 3 and not pref.skip[s.id] then
            r.queue[#r.queue+1] = {step=s, index=i, state=st}
        end
    end
    -- A call that opens inside an objective area can be finished on the
    -- same visit. Only interrupt the earlier task once both are in the log.
    local lead = r.queue[1]
    if lead and lead.state==1 and pref.focus~=lead.step.id then
        for i,entry in ipairs(r.queue) do
            if entry.step.alongside==lead.step.id and (entry.state==1 or entry.state==2) then
                table.insert(r.queue,1,table.remove(r.queue,i))
                break
            end
        end
    end
    r.current = r.queue[1]
    return r
end

-- Detours only use the player's visible journal. They never change route
-- order, mark a step complete, or infer that a quest is available nearby.
function G.detours(log, level, chapter)
    local candidates = {}
    for id,q in pairs(log) do
        if (q.state == 1 or q.state == 2) and not q.hidden and q.title and q.title ~= ""
           and (not chapter or book.byQuest[id] ~= chapter.key) then
            local rank = math.abs((q.level or level)-level) + (q.state == 2 and -3 or 0)
            candidates[#candidates+1] = {id=id, title=q.title, rank=rank, level=q.level}
        end
    end
    table.sort(candidates, function(a,b) return a.rank < b.rank or (a.rank==b.rank and a.id<b.id) end)
    return candidates
end
