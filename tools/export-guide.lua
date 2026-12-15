-- lua5.1 tools/export-guide.lua > guide.tsv
-- Offline itinerary only. No character or server state. Keep the branch
-- selectors even if your first client follows only one side.
dofile("addons/NexusGuide/Routes.lua")
local function row(...)
    local a={}
    for i=1,select("#",...) do
        local v=select(i,...)
        a[i]=v==nil and "" or tostring(v)
        assert(not a[i]:find("[\t\r\n]"), "invalid guide TSV field")
    end
    print(table.concat(a,"\t"))
end
row("version","chapter","faction","zone","area","levels","onward","order","quest","title",
    "giver","receiver","tip","parent","choice","race","exclude_race","after","default","bypass","alongside")
for _,c in ipairs(NexusGuideBook.chapters) do
    for i,s in ipairs(c.steps) do
        row(NexusGuideBook.version,c.key,c.side,c.zone,c.name,c.levels,c.onward,i,s.id,s.name,
            s.giver,s.receiver,s.tip,s.parent,s.choice,s.race,s.excludeRace,s.after,s.default,s.bypass,s.alongside)
    end
end
