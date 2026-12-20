-- The itinerary is data, independent of Apollo. tools/export-guide.lua reads
-- the same chapters for offline consumers. IDs refer to Build 16042 Quest2.
NexusGuideBook = {version = 1, chapters = {}, byKey = {}, byQuest = {}}
local book, current = NexusGuideBook
local function chapter(key, side, zone, name, levels, onward)
    current = {key=key, side=side, zone=zone, name=name, levels=levels, onward=onward, steps={}}
    book.chapters[#book.chapters+1] = current
    book.byKey[key] = current
end
-- A nil receiver means return to the giver. An explicit empty string
-- describes an automatic transition. "parent" is a quest to keep open.
local function q(id, name, giver, receiver, tip, options)
    local step = options or {}
    step.id, step.name, step.giver, step.receiver, step.tip = id, name, giver, receiver or giver, tip
    current.steps[#current.steps+1] = step
    book.byQuest[id] = current.key
end

local function novice(side, guide, a)
    chapter("virtuality-"..side, side, 4961, "Nexus Virtuality", "1-3")
    q(a[1], "Navigating Nexus", "Rider's Reef", "", "Follow the floating arrows. Try each movement as it appears.")
    q(a[2], "Navigating Nexus", "Hoverboard Projector", "", "Ride through the gates in order. Cross the finish before using the Combat Projector.")
    q(a[3], "The Face of the Enemy", "Warfare Woods", "", "Step out of the mine telegraph. At the turret, wait for the interrupt prompt.")
    q(a[4], "The Face of the Enemy", guide, "", "Accept A Claim to Stake from "..guide.." to continue.")
    q(a[5], "A Claim to Stake", guide, "Phineas T. Rotostar", "Take the Housing Projector. Meet two architects, two experts, then the sky and music specialists.")
    q(a[6], "Lots in Store!", "Phineas T. Rotostar", guide, "The purchase is optional. Use the Mission Projector to reach Solitude.")
    q(a[7], "Servicing Circuitry", guide, nil, "Follow the objective order. Use all three circuit switches.")
    q(a[8], "Deconstruct the Construct", "Datachron or "..guide, guide.." in the docking bay", "Jump through the glowing orbs. Defeat the construct, then take the Cryo Projector.")
    q(a[9], "Bon Voyage", guide, side=="E" and "Scout Frostfield" or "Lieutenant Ticus",
        side=="E" and "Choose Everstar Grove for Celestion or Northern Wilds for Algoroc."
        or "Choose Crimson Isle or Levian Bay. Both routes lead to Ellevar.")
end
novice("E", "Dorian Walker", {10513,10527,10518,10529,10525,10540,10519,10520,10528})
novice("D", "Artemis Zin", {10521,10532,10524,10533,10526,10541,10522,10523,10530})

chapter("crimson", "D", 622, "Crimson Isle", "3-6", "lightreach")
local mondo, kezrek = "Mondo Zax", "Kezrek Warbringer"
q(9127, "Welcome to Crimson Isle", "Lieutenant Ticus", mondo, "Look for Mondo on the beachhead.")
q(5593, "Mind the Mines, Scrap the Scrab", mondo, nil, "Disarm mines on the beach. Watch for the call to Megatech.", {choice="beach", excludeRace=5})
q(5595, "Blood in the Sand", "Drezkar on the Savage Coast", kezrek, "Look for the mines along the Savage Coast.", {choice="beach", race=5})
q(5573, "Powering Down", mondo, nil, "Enter Megatech and answer the stasis call. Check all three regulator markers.", {choice="power", excludeRace=5})
q(5575, "Seizing Power", kezrek, nil, "Take the stasis call inside Megatech. Disable all three regulators.", {choice="power", race=5})
local jump = "Stand directly beneath a floating soldier and jump. Move to a different beam after each rescue."
q(8855, "Stasis, Interrupted", mondo, nil, jump, {choice="beam", excludeRace=5, alongside=5573})
q(8856, "Stasis, Interrupted", kezrek, nil, jump, {choice="beam", race=5, alongside=5575})
q(7036, "Introduction to the Zax", kezrek, mondo, "Report to Mondo at the forward base.", {race=5})
q(5814, "Forward March", mondo, "Mondo at the forward base", "Follow the turn-in marker ahead of you. Leave the beachhead behind.")
q(5596, "Ordnance Recovery", mondo, nil, "Reach Crash Site Alpha. If you find only two, check the eastern marker for the third.")
q(5597, "Dregs and Thieves", mondo, nil, "Search Scarhide Camp for six caches of Chua Explosives.")
q(5604, "Tactical Demolitions", mondo, nil, "Sabotage three different anti-air cannons. Look for the ramps.")
q(5623, "Moving Up", mondo, "Mondo at Megatech Station", "If Kezrek already offers Enforced Radio Silence, continue with him.", {bypass=5580})
q(5580, "Enforced Radio Silence", kezrek, nil, "Pick up Heavy Armor here too. Use the controls on both towers.")
q(5583, "Heavy Armor", kezrek, nil, "Interact with the Exile tanks to sabotage them.")
q(5594, "Last Resistance", kezrek, "Kezrek by Datachron", "Find the fuel beside the warbot. Board the transport when the objective changes.")

chapter("levian", "D", 1304, "Levian Bay", "3-6", "lightreach")
local artemis, caretaker = "Artemis Zin", "The Caretaker"
q(9126, "Welcome to Levian Bay", "Lieutenant Ticus", "Pilot Icarios", "Find Icarios at Stormcaller Landing.")
q(6780, "Lighting the Way", "Pilot Icarios", "Wingman Volaticus")
q(5856, "Find Artemis Zin", "Wingman Volaticus", artemis, "Head to Seaspine Point.")
q(5857, "Eldan Insecurity", artemis, nil, "Pick up Rerouting Power before setting out.")
q(5867, "Rerouting Power", artemis)
q(5868, "Enter the Station", artemis, "Artemis inside the vault", "Use the Eldan Terminal, then take the surface teleporter.")
q(6789, "Introduction to the Caretaker", artemis, caretaker)
q(5859, "Seizing Control", caretaker, nil, "Take the pad to Security Hub Sigma. Answer the repairs call before returning.")
q(5860, "Automated Repairs", "Datachron in Security Hub Sigma", caretaker, "Work on the repairs before taking the pad back to the vault.", {alongside=5859})
q(5959, "The Key to Power", caretaker, nil, "Take the pad to Engineering Sublevel Theta. Watch for Skeech Incursion.")
q(5960, "Skeech Incursion", caretaker, nil, "Finish this while you are in Engineering Sublevel Theta.", {alongside=5959})
q(5861, "Unlocking Knowledge", caretaker, artemis)
q(8826, "The Elder Cube", artemis, "Artemis at Greyshore")
q(5864, "Unwelcome Guests", "Kevo at Greyshore")
q(5865, "Lost in the Fog", artemis, nil, "Use the Surfskitter Cave teleporter and check the beacons at Greyshore.")
q(5866, "A Daring Escape", artemis, "Artemis at Lightreach Mission", "Finish the Exile Warbot encounter and take the ship to Ellevar.")

chapter("everstar", "E", 1414, "Everstar Grove", "3-6", "greenbough")
local victor, myala, arwick = "Victor Lazarin", "Queen Myala", "Arwick Redleaf"
q(9113, "Welcome to Everstar Grove", "Scout Frostfield", "Fenra Skytree")
q(6296, "Nature's Uprising", "Fenra Skytree", "Lucy Lazarin", "Free four Exiles from Bramble Traps while clearing Mystwings.")
q(7499, "The Arboretum", "Lucy Lazarin", victor, "Enter the laboratory.", {choice="lab", race=16})
q(8804, "The Arboretum", "Lucy Lazarin", victor, "Enter the laboratory.", {choice="lab", excludeRace=16})
q(6298, "Living Batteries", victor, nil, "Look for Grove Guardians.")
q(6301, "Root Resuscitation", "Datachron", victor, "Use both controllers, Livingroot and Lifebranch.")
q(6302, "Waking Elderoot", victor, "Elderoot", "Use the Espernetic Interface.")
q(7540, "Elderoot's Request", "Elderoot", nil, "Keep this quest open through both Victor and Myala's chains.")
q(6303, "A Plagued Forest", victor, nil, "Collect samples from the Barkblight parasites.", {parent=7540})
q(6304, "Save the Keepers", myala, nil, "Free five Livingroot Keepers.", {parent=7540})
q(6305, "Queen of the Blight", "Datachron", victor, "Bring down the Barkblight Queen and check her loot.", {parent=7540})
q(6306, "Mender Bender", "Datachron", myala, "Look for the Livingroot Menders.", {parent=7540})
q(8784, "Everything You Ever Wanted to Know", "Elderoot", myala, "Speak to Elderoot before leaving.")
q(6335, "Taking the Offensive", myala, arwick)
q(6310, "Arwick's Revenge", arwick, nil, "Fight the Firestorm forces until the meter fills.")
q(6312, "Dominion's Demise", "Datachron", myala, "Take down the Firestorm Tank.")
q(6844, "The Path to Celestion", myala, arwick, "Use the portal to Celestion. Meet Arwick at Glenview's Bulwark.")

chapter("wilds", "E", 35, "Northern Wilds", "3-6", "tremor")
local durek, brightland = "Commander Durek", "Deadeye Brightland"
q(9112, "Welcome to Northern Wilds", "Scout Frostfield", durek)
q(3480, "Reporting for Duty", durek, brightland, "Free three trapped survivors near the landing site.")
q(3667, "The Tower", brightland, "Master Control Panel", "Inspect the panel at the tower.")
q(3486, "Empowered Tower", "Master Control Panel", nil, "Follow the power cables north from the tower.")
q(3671, "Setting Up Camp", "Datachron", brightland, "Give the call a few seconds after restoring power.")
q(3797, "Securing the Area", durek, nil, "Collect Scattered Supplies on the same trip.")
q(3741, "Scattered Supplies", durek)
q(3668, "Indigenous Intelligence", brightland, "Bartol Sunward", "Talk to Scientist Lusk and check the imprisoned survivors.")
q(3886, "Fiery Distraction", "Datachron or Commander Durek", durek)
q(3673, "Contact with Thayd", brightland)
q(3670, "Calm Before the Storm", "Datachron", "Brightland at Camp Icefury")
q(3487, "Shellshock!", brightland, nil, "Visit all four Dominion cannons.")
q(3963, "More Important Than Revenge", brightland, "Brightland at Tremor Ridge", "Use the Ship Controls to travel to Algoroc.")

chapter("lightreach", "D", 37, "Ellevar / Lightreach Mission", "6", "storm")
q(6602, "First Impressions", "Artemis Zin", "Toric Antevian", nil, {choice="arrival", after=5866, default=true})
q(6811, "First Impressions", "Artemis Zin", "Toric Antevian", nil, {choice="arrival", after=5594})
q(9454, "Venture into Ellevar!", "Venture Board", "Toric Antevian", nil, {choice="arrival"})
q(6603, "Lightreach Mission", "Toric Antevian", "Guardian Villos", "Keep this quest while helping Villos, Lucus and Artemis.")
q(6607, "Heightened Security", "Guardian Villos", nil, "Pick up the other two jobs before leaving Lightreach.", {parent=6603})
q(6608, "Building Up the Mission", "Woodworker Lucus", nil, nil, {parent=6603})
q(6609, "Mysteries from the Lake", "Artemis Zin", "Kevo", "Report the findings to Kevo.", {parent=6603})
q(6604, "Vigilance", "Guardian Villos")
q(6605, "Against All Odds", "Guardian Villos")
q(6606, "Recognition of Faith", "Toric Antevian")

chapter("storm", "D", 37, "Ellevar / Stormseeker Village", "7", "vigil")
q(6587, "All In Good Faith", "Pyrius Octavian", "Elder Spirit-Walker", "Help all three elders, then return to Spirit-Walker.")
q(6592, "Mouths To Feed", "Elder Mist-Dancer", nil, nil, {parent=6587})
q(6593, "Spirits To Tend", "Elder Wave-Caller", nil, nil, {parent=6587})
q(6594, "Hearts To Grow", "Elder Brood-Mother", nil, nil, {parent=6587})
q(6588, "Fair Trade", "Elder Spirit-Walker", "Pyrius Octavian", "Stay with the Lifter until it reaches the destination.")
q(6589, "Treacherous Territory", "Poisoned Spirit-Walker", nil, "Stay near the objective through the last wave.")
q(6590, "The Cruel and the Credulous", "Poisoned Spirit-Walker", "Toric Antevian")
q(6591, "The Face of Justice", "Toric Antevian")

chapter("vigil", "D", 37, "Ellevar / Vigilant's Stand", "8", "webwood")
q(6575, "A Healing Hand", "Guardian Zelcon")
q(6576, "The Storm's Power", "Guardian Zelcon", nil, "Take Unfortunate Force on the same trip.")
q(6577, "Unfortunate Force", "Guardian Zelcon")
q(6578, "The Wrath of the High Priest", "Toric Antevian")

chapter("webwood", "D", 37, "Ellevar / The Webwood", "9", "facility")
q(7110, "Priority One Distress Call", "Toric Antevian", "Nerissa Artan", "Follow this lead from Vigilant's Stand if you finished The Wrath of the High Priest.", {bypass=6887})
q(6887, "Out For Lunch", "Nerissa Artan", nil, "Pick up Ringo's work as well.")
q(6888, "Kill Them All... for Science", "Ringo Hax")
q(6889, "Better, Faster, Stronger", "Ringo Hax")
q(6890, "Lost In The Woods", "The Highborn: Eldan Dreams", "Nerissa Artan")
q(6891, "Bug Zapper", "Nerissa Artan")
q(6892, "Pincer Business", "Ringo Hax")
q(6893, "Egg-Septional Coordination", "Webwood Taskmaster")

chapter("facility", "D", 37, "Ellevar / Bio-Mech Facility 498", "10", "ah47")
q(6910, "The Datacube Tells All", "Lead Excavator Radek Villius")
q(6911, "Creepy Origins", "Lead Excavator Radek Villius")
q(6912, "Lost in Translation", "Lead Excavator Radek Villius")
q(6913, "Seeing is Believing", "Lead Excavator Radek Villius", nil, "Follow the interior route inside Facility 498.")

chapter("ah47", "D", 37, "Ellevar / AH47 Complex", "11", "plains")
q(6878, "Deciphering the Unknown", "Calidor Antevian")
q(6879, "Blackout", "Calidor Antevian")
q(6880, "Fade from Black", "Calidor Antevian")
q(6881, "An Eerie Eldan Glow", "Calidor Antevian")
q(6882, "Blinding Light", "Calidor Antevian", "Toric Antevian")
q(6883, "Shimmer of Hope", "Toric Antevian")

chapter("plains", "D", 37, "Ellevar / Emerald Plains", "12", "tideborn")
q(6664, "The Infamous Corrigan Doon", "Lord Horacos", "Corrigan Doon")
q(6612, "Sobering Up", "Corrigan Doon")
q(6613, "Locating the Crash Site", "Corrigan Doon")
q(6615, "Ravenok Menace", "Adalno")
q(6616, "Scaring the Scavengers", "Emergency Supply Kit", "Lord Horacos")
q(6617, "Identifying the Deceased", "Corrigan Doon")

chapter("tideborn", "D", 37, "Ellevar / Tideborn Station", "12", "depths")
q(6644, "Copperworth Village", "Corrigan Doon", nil, "Finish the work for Corrigan Doon in the Emerald Plains first.")
q(6681, "Rescue at Tideborn Station", "Corrigan Doon")
q(6734, "Knock Knock", "Corrigan Doon", nil, "Take the entrance to the Tideborn Facility.")

chapter("depths", "D", 37, "Ellevar / Diluvian Depths", "12-13")
q(6636, "Ikthian Insights", "Agent Cognosa")
q(6634, "Unidentified Flying Object", "Agent Cognosa")
q(6635, "Dead End", "Agent Cognosa")
q(6637, "Out of Your Depth", "Agent Cognosa")
q(6640, "Advanced Science", "Agent Cognosa")
q(6641, "A Narrow Escape", "Agent Cognosa")

chapter("darkspire", "D", 37, "Ellevar / Darkspire Wilds", "12")
q(6648, "A Vigilant Defense", "Radiant Warden Vezir", nil, "Hold the site through the last wave.")
q(6649, "Into the Woods", "Radiant Warden Vezir", "Professor Cornelius")
q(6650, "Scientific Method", "Professor Cornelius")
q(6778, "Prisoner to the Mordesh", "Radiant Warden Vezir", "Professor Cornelius")
q(6652, "Planned Fallout", "Professor Cornelius")
q(6653, "The Antidote", "Professor Cornelius", "Radiant Warden Vezir")

chapter("prosperity", "D", 37, "Ellevar / Prosperity Caverns", "14")
q(8785, "Undermining Operation", "Protostar Junior SRAC", nil, "Override Alpha and Beta, then face Drillmaster Gurren before using the Delta panel.")

chapter("bloodfire", "D", 483, "Deradune / Bloodfire Village", "6-7", "jagged")
q(3165, "Bloodrush", "Huntress Kezzia", nil, "Start with Kezzia at Bloodfire Village. The Datachron can also offer this hunt.")
q(3167, "Scent of Blood", "Huntress Kezzia")
q(3170, "Blood for Blood", "Huntress Kezzia")
q(3302, "Mojo Moodies", "Apprentice Laveka", nil, "Look for Apprentice Laveka or answer her call.")
q(3304, "Tamolo's Necromojo", "Apprentice Laveka")

chapter("jagged", "D", 483, "Deradune / Jagged Rock", "8", "range")
q(5943, "Scout Jagged Rock", "Clanlord Makaza", "Scout Malius", "Finish both the hunt and the Moodies chain before taking this lead.")
q(5606, "Soften Them Up", "Scout Malius")
q(5607, "Capture the Mercenary", "Scout Malius", "Clanlord Makaza")
q(5608, "What's Mine is Mine", "Clanlord Makaza", nil, "Search for miners and minebots on the same loop.")
q(3162, "Communications Blackout", "Clanlord Makaza")
q(3160, "Cornered Prey", "Clanlord Makaza")

chapter("range", "D", 483, "Deradune / Feralplain", "9", "lab79")
q(5625, "Small Modifications", "Minion Togor", nil, "Visit the Testing Range at Feralplain.")
q(5626, "The Carnivorizor", "Minion Togor", "Supervisor Renla")
q(5627, "Rogue Razortails", "Supervisor Renla")
q(5628, "Huge Success!", "Supervisor Renla", "Minion Togor")

chapter("lab79", "D", 483, "Deradune / Hillscourge", "9", "perch")
q(5714, "Turn Up the Heat", "Scientist Twilo")
q(5693, "Into the Lab Below", "Professor Ontus")
q(5694, "Fragments of the Past", "Researcher Martinus", "Professor Ontus", "Use the Exo-Lab 79 entrance pad. Get close to the datacube to interact.")
q(5695, "Powering the Fail-Safe", "Professor Ontus")
q(5696, "Terminated!", "Professor Ontus", nil, "Use the Power Controller, survive the waves and activate the fail-safe.")

chapter("perch", "D", 483, "Deradune / Bloodtalon Perch", "10", "owanee")
q(5509, "Hearts and Minds and Wings", "Lord Voricus", "Emissary Autarka")
q(5510, "Diplomatic Preparations", "Emissary Autarka")
q(5511, "Hostile Negotiations", "Emissary Autarka", "Clanlord Makaza")
q(5512, "Rescue the Emissaries", "Clanlord Makaza", "Emissary Autarka's Head")
q(5513, "Challenge the Strongest", "Clanlord Makaza")
q(5514, "Innovative Methods", "Mondo Zax")

chapter("owanee", "D", 483, "Deradune / Owanee Basin", "12", "witchwake")
q(5924, "A Shocking Solution", "Biologist Ari")
q(5881, "Conservation Efforts", "Conservationist Caius", "Biologist Ari")
q(5911, "Lost Mammodin", "Biologist Ari")
q(5914, "Delivering the Bad News", "Biologist Ari", "Conservationist Caius")
q(5915, "Poacher Hunt", "Conservationist Caius")
q(5921, "Hunters Become Hunted", "Conservationist Caius")
q(5922, "What Must Be Done", "Conservationist Caius")

chapter("witchwake", "D", 483, "Deradune / Witchwake", "13", "a37")
q(3622, "A Grave Threat", "Bloodshaman Kuraz", "Cairnguard Drakuz")
q(5883, "Honor the Dead", "Cairnguard Drakuz", "Apprentice Laveka")
q(5925, "A Meeting in Darkness", "Apprentice Laveka", "Cairnguard Drakuz")
q(5926, "Righteous Fury", "Cairnguard Drakuz", "Apprentice Laveka")
q(5927, "A Violent End", "Apprentice Laveka", "Cairnguard Drakuz")

chapter("a37", "D", 483, "Deradune / Leviathan's Rest", "13")
q(5972, "Find Lady Zin", "Kevo", "Artemis Zin")
q(5918, "Eldan Decryption", "Artemis Zin")
q(5919, "Hostile Acquisitions", "Artemis Zin")
q(5920, "Unlocking the Gate", "Artemis Zin")
q(5958, "Ticket to Ride", "Artemis Zin", "The Caretaker", "Take the entrance pad into Exo-Lab A37.")
q(5992, "Security Sync", "The Caretaker", nil, "Pick up Fragmented Memory before leaving the Caretaker.")
q(5993, "Fragmented Memory", "The Caretaker")
q(5905, "Organic Dismemberment", "The Caretaker", nil, "Complete Security Sync and Fragmented Memory inside the lab first.")
q(5907, "The Icing on the Cake", "Artemis Zin")

chapter("greenbough", "E", 248, "Celestion / Greenbough Glen", "6", "woodhaven")
q(6670, "Reclaiming Greenbough", "Arwick Redleaf", nil, "Pick up A Fiery Escape at the same time.")
q(6671, "A Fiery Escape", "Arwick Redleaf")
q(6672, "Greenbough Guardian", "Arwick Redleaf")
q(6673, "Firefighting", "Arwick Redleaf")
q(6805, "Journey to Woodhaven", "Arwick Redleaf")

chapter("woodhaven", "E", 248, "Celestion / Woodhaven", "7-8", "grimveil")
q(6618, "Sanctuary Enshrined", "Arwick Redleaf")
q(6620, "Predators and Prey", "Arwick Redleaf", nil, "Take Tools of the Trade before leaving Arwick.")
q(6621, "Tools of the Trade", "Arwick Redleaf")
q(6626, "End of the Elders", "Arwick Redleaf")
q(6622, "Preyfinder's Demise", "Arwick Redleaf")

chapter("grimveil", "E", 248, "Celestion / Grimveil Enclave", "8", "hijunga")
q(6659, "A Visit to the Doctor", "Apprentice Brekowski", "Physician Boravic")
q(6660, "Information Extraction", "Physician Boravic")
q(6661, "Moodie Necropsy", "Physician Boravic")
q(6662, "Grave Robbery", "Physician Boravic")
q(6663, "Relic Calling", "Physician Boravic")

chapter("hijunga", "E", 248, "Celestion / Hijunga Village", "9", "sylvan")
q(6998, "Gargantuan Tale", "Chief Chugach")
q(6999, "Hijunga Defenses", "Chief Chugach", nil, "Pick up both village jobs before heading out.")
q(7000, "Rowsdower at Stake", "Chief Chugach")
q(7002, "Breaking Free", "Chief Chugach")
q(7003, "Swapping Troubles", "Trader Lukadat")

chapter("sylvan", "E", 248, "Celestion / Sylvan Glade", "9", "tangle")
q(7022, "Herbal Remedy", "Consort Yaenna", "Queen Myala Everstar")
q(7357, "Trials of a Matria", "Queen Myala Everstar", "Consort Yaenna")
q(7023, "Sylvan Test of Spirit", "Consort Yaenna", "Queen Myala Everstar")
q(7024, "Sylvan Test of Courage", "Queen Myala Everstar")
q(7025, "Sylvan Test of Heart", "Queen Myala Everstar")
q(8759, "Crowning Ceremony", "Consort Yaenna", "Matria Yaenna")

chapter("tangle", "E", 248, "Celestion / Tanglewood", "10", "zeta")
q(6968, "Gather the Crew", "Tomas Borgoli")
q(6969, "Making Contact", "Tomas Borgoli")
q(6970, "Follow the Data", "Tomas Borgoli")
q(6971, "A Taste of Augmentation", "Safety Avatar")
q(6972, "Caretaker Showdown", "Safety Avatar", "Tomas Borgoli")

chapter("zeta", "E", 248, "Celestion / Junction Zeta", "11", "grimhold")
q(6981, "Ghost Intel", "Recruiter Emilija", "Director Romavek", "Return at level 11 after Caretaker Showdown.")
q(6982, "Reprogramming Interrogation", "Director Romavek")
q(6983, "Sum Zero Aggressor", "Director Romavek")
q(6987, "Invasive Intelligence", "Cryptoanalyst Ksenia")
q(6989, "Listen Like Shadows", "Operative Viktovich", nil, "Collect all five ICI Datachrons.")
q(6990, "Research and Development", "Inventor Kue")

chapter("grimhold", "E", 248, "Celestion / Grimhold", "12-13")
q(6995, "Primal Extraction", "Victor Lazarin")
q(6897, "Decontamination", "Harrower Krimzon")
q(6898, "On Chernobog's Trail", "Harrower Krimzon", "Grim Reaper Lukov")
q(6899, "Ring of Fire", "Grim Reaper Lukov")
q(6900, "Ravenous Dusk", "Grim Reaper Lukov")
q(6901, "The Reaper's Harvest", "Grim Reaper Lukov", "Harrower Krimzon")

chapter("tremor", "E", 13, "Algoroc / Tremor Ridge", "6-8", "crystal")
q(3780, "Deadstar Annihilation", "Deadeye Brightland", nil, "Take the local rescue and mine jobs while at Tremor Ridge.")
q(4520, "Tremor Ridge Kidnappings", "Prospector Tashmore")
q(4544, "Sweep and Clear", "Corporal Tognar")
q(3782, "Dead Silence", "Deadeye Brightland", "Sergeant Kormak")

chapter("coldwater", "E", 13, "Algoroc / Coldwater Gulch", "7")
q(4525, "Repairing the Core", "Protostar Operations Supervisor")
q(4528, "Bots Can't Swim", "Protostar Operations Supervisor")
q(4530, "Protostar Pure Loftite Survey", "Loftite Extraction Expert")
q(4536, "Yeti Extermination", "Loftite Extraction Expert")

chapter("crystal", "E", 13, "Algoroc / Crystal Shards", "8", "gallow")
q(3785, "Unwelcome Guests", "Sergeant Kormak")
q(3765, "He's the Brains", "Sergeant Kormak")
q(3766, "They're Back!", "Sergeant Kormak", "Deadeye Brightland")
q(3770, "Finish Him!", "Deadeye Brightland", nil, "Follow the encounter into the Skull's Eye, then use the escape pod.")

chapter("gallow", "E", 13, "Algoroc / Gallow", "9", "kain")
q(4764, "A Noble Deed", "Widow Goldcastle")
q(4780, "Sizing Up the Situation", "Widow Goldcastle", "Chronicler Herrick Grenfell")
q(5234, "Alerting the Judge", "Chronicler Herrick Grenfell", "Holographic Data Transmitter")
q(4784, "The Justice Assembly", "Judge Kain", "Judge Kain's Arm")
q(4789, "The Next Steps", "Judge Kain's Arm", "Chronicler Herrick Grenfell")

chapter("kain", "E", 13, "Algoroc / Judge Kain", "9-11", "excavation")
q(4786, "An Explosive Disruption", "Chronicler Herrick Grenfell")
q(4707, "An Emergency of Granok Proportions", "Justice Graybank", "Doc Moonwell")
q(4713, "Medical Mishap", "Doc Moonwell")
q(4719, "Beyond the Realm of Medicine", "Judge Kain", "Foreman Halsen")
q(4785, "Emergency Extraction", "Foreman Halsen", "Judge Kain")
q(4294, "A Call to Arm", "Botsmith Redfield")
q(3939, "Alpha Strike", "Judge Kain")
q(3930, "The Final Showdown", "Justice Graybank", "Judge Kain")
q(5425, "Gallow's Savior", "Judge Kain", "Chronicler Herrick Grenfell")

chapter("excavation", "E", 13, "Algoroc / Eldan Excavation", "12-13")
q(4978, "Coming in Hot!", "Trooper Gorok")
q(4842, "Power Surge", "Trooper Kerrika")
q(5465, "Shields Up", "Trooper Gorok", "Eldan Shield Generator")
q(4989, "Clear a Path to Belle", "Trooper Gorok", "Belle Walker")
q(4987, "Spawned Out", "Belle Walker")
q(4826, "Power Struggle", "Belle Walker", "Rusty")
q(4825, "Closing the Circuit", "Bolt", nil, "Complete both Power Struggle and Spawned Out before returning.")
q(4853, "Last One In, Shut the Door", "Rusty", "Belle Walker")
q(4899, "Confronting the Caretaker", "Belle Walker", "The Caretaker")

chapter("refuge", "E", 29, "Galeras / Crash Site", "14", "tempest")
q(4944, "Unlikely Heroes", "Sergeant Renzig")
q(4947, "Crash Site Chaos", "Daniel Bronson")
q(4967, "Battlefield Promotion", "Daniel Bronson", "Commander Kriton")
q(4759, "Last-Second Support", "Commander Kriton", nil, "Keep this quest open while completing the three support assignments.")
q(4954, "Defend the Gate", "Kit Brinny", nil, "Defend the gate until the waves end.", {parent=4759})
q(4955, "Power Restoration", "Matthias Black", nil, nil, {parent=4759})
q(4761, "Anti-Air Support", "Daniel Bronson", nil, nil, {parent=4759})
q(4765, "Helping Hand", "Commander Kriton")
q(4925, "Capturing Intel", "Commander Kriton")
q(4766, "Show and Tell", "Commander Kriton")
q(4945, "Thorn in Our Side", "Commander Kriton")
q(4950, "Change of Plans", "Commander Kriton")
q(4767, "Pack Your Bags", "Commander Kriton", "Mayor Crofton")

chapter("tempest", "E", 29, "Galeras / Tempest Refuge", "15", "kara")
q(5207, "Evacuate Tempest Refuge", "Mayor Crofton")
q(5124, "Beyond the Barricades", "Mayor Crofton")
q(4753, "Defense Breach", "Mayor Crofton")
q(4926, "Calling the Arkship", "Mayor Crofton", "Sergeant Kara")

chapter("kara", "E", 29, "Galeras / Kara's Camp", "16-17", "lab83")
q(4791, "Setting Up Shop", "Sergeant Kara")
q(5167, "Advance Recon: Central Base", "Agent Ostrow")
q(4792, "Taste of Their Own Medicine", "Poison Canister", "Sergeant Kara")
q(4793, "Explosive Ammunition", "Crimson Supply Operator loot", "Sergeant Kara", "Check Crimson Supply Operators for the quest starter. Use three different cargo lifters.")
q(4794, "Crash Reprogramming Course", "Sergeant Kara")
q(4795, "Important Personnel", "Sergeant Kara")
q(4796, "Turn Their Guns", "Sergeant Kara")
q(5168, "Advance Recon: Fuel Depot", "Agent Ostrow")
q(5169, "Advance Recon: Prison Camp", "Agent Ostrow")
q(4798, "Find Corporal Fellrock", "Sergeant Kara", "Corporal Fellrock")
q(4799, "Leave No Man Behind", "Corporal Fellrock", nil, "Rescue Kendra from the Noxbane Prison Cage. Look for her at camp afterwards.")
q(4800, "Prison Break", "Corporal Fellrock")
q(4801, "Deadly Gas", "Kendra Fellrock")
q(4803, "The Time to Strike", "Sergeant Kara")
q(4805, "Striking Morale", "Sergeant Kara", "Trooper Rowe", "Plant the flag and hold the position.")
q(4806, "Confront Colonel Audax", "Trooper Rowe")

chapter("lab83", "E", 29, "Galeras / XAS Excavation", "17", "belle")
q(4847, "Anomalous Augmentation", "Sue Digstone")
q(4846, "The Hidden Excavation", "Sue Digstone")
q(5003, "The Plot Thickens", "Sue Digstone")
q(4850, "Spurious Logic", "Sue Digstone")
q(4851, "The Eldan Augmentor", "Sue Digstone", nil, "Take the pad into Exo-Lab 83. Check the transmitter before returning.")

chapter("belle", "E", 29, "Galeras / Power of Air", "18", "xas")
q(4907, "Power of Air", "Belle Walker", nil, "Operate all three switches. Wait for Belle at her panel.")
q(4908, "If It Ain't Broke, Break It", "Belle Walker")
q(4909, "Balancing Power", "Belle Walker")
q(4928, "High Cliff Research", "Scientist Sabbatha")
q(4929, "Delicious Datachron", "Field Researcher Mikhah")

chapter("xas", "E", 29, "Galeras / XAS Forward Camp", "19", "skywatch")
q(4506, "Missing Scientists", "Lead Scientist Armin", nil, "Search each tent and stay there for a few seconds.")
q(4507, "Establish a Perimeter", "Lead Scientist Armin")
q(4508, "Taken Away", "Lead Scientist Armin")
q(4510, "Rescuing the Taken", "Lead Scientist Armin", nil, "Check Wind-Wail for a tome that starts a side quest.")
q(4509, "Urgent Rescue", "Lead Scientist Armin")
q(4512, "Power Unleashed", "Lead Scientist Armin")

chapter("skywatch", "E", 29, "Galeras / Skywatch", "20")
q(4665, "The Dominion Is Coming!", "Sergeant Royce")
q(4663, "Emergency Rescue", "Sergeant Royce")
q(4664, "Under Attack", "Sergeant Royce")
q(4666, "Take the Fight to Them", "Corporal Darby", "Commander Durek", "Answer Darby's call. Head to the rendezvous after Vog.")
q(4667, "Burn It Down", "Commander Durek")

chapter("marcus", "D", 36, "Auroria / Agent Marcus", "14-15", "grachus")
q(3751, "Citizen Concerns", "Agent Marcus")
q(5630, "Gruesome Secrets", "Agent Marcus")
q(3753, "The Truth Comes Out", "Agent Marcus", "Governor Aluviel")
q(5640, "Deadly Samples", "Agent Marcus", "Alchemist Pontinia")
q(5641, "Trial and Error", "Alchemist Pontinia")
q(5643, "The Savior of Hycrest", "Agent Marcus", "Governor Aluviel")
q(5647, "Report to the Gates", "Governor Aluviel", "Gate Guard Malik")
q(5646, "Quarantine", "Gate Guard Malik")
q(2599, "Emergency Broadcast", "Governor Aluviel", "Lord Benevolo")

chapter("grachus", "D", 36, "Auroria / Guard Captain Grachus", "15", "cubig")
q(5613, "Radio Silence", "Guard Captain Grachus", "Flasia Arvina")
q(5614, "Self-Reliance", "Vetina Casca", "Flasia Arvina")
q(5615, "Search Party", "Vetina Casca")
q(5616, "The Poxbrew Enclave", "Guard Captain Grachus")
q(5618, "The New Plague", "Guard Captain Grachus")
q(5620, "Taking Ehlsa Alive", "Guard Captain Grachus")
q(5621, "Forever Honored", "Governor Aluviel")

chapter("cubig", "D", 36, "Auroria / Production Facility", "16", "hivestrike")
q(5955, "The Red Tape of Courage", "Production Facility Manager")
q(3890, "Security Upgrades", "Production Facility Manager", "Senior Security Specialist")
q(3891, "The Great Cubig Heist", "Senior Security Specialist")
q(3901, "Not Fit For Consumption", "Production Facility Manager")
q(5944, "Here a Minute Ago", "Production Facility Manager", "Protostar Assistant Manager")
q(3902, "The Prime Cubig", "Protostar Assistant Manager", "Production Facility Manager", "Finish Here a Minute Ago for the Production Facility Manager.")

chapter("hivestrike", "D", 36, "Auroria / Hivestrike Grove", "17", "blackheart")
q(5979, "Station D-7 Relief", "Honeyworks Packaging Lead")
q(4331, "Demanding Backup", "Mondo Zax", nil, "Answer Mondo's call after Station D-7. Find his camp beside the Settler Depot.", {bypass=5991})
q(5991, "Artillery for Breakfast", "Mondo Zax", nil, "Pick up Order of Battle before you leave.")
q(6032, "Order of Battle", "Mondo Zax")
q(6016, "Munitions Demolitions", "Assistant Frezemi Wrizz", "Mondo Zax")
q(6010, "Extreme Prejudice", "Mondo Zax")

chapter("blackheart", "D", 36, "Auroria / Blackheart", "18", "burrow")
q(6313, "Citizens Under Siege", "Aviator Ralyus", "Lord Syrus")
q(6324, "Defenses Offline", "Lord Syrus")
q(6332, "Disable the Detonators", "Lord Syrus")
q(6440, "Dominion Reserves", "Engineer Titani")
q(6346, "Detonator Duplicates", "Engineer Titani")
q(6355, "Close The Portals", "Lord Syrus")
q(6388, "Blackheart Prisoners", "Lord Syrus")
q(6397, "Ritual Intervention", "Lord Syrus")

chapter("burrow", "D", 36, "Auroria / Malignant Burrow", "19", "windfall")
q(6188, "Breaker of Bonds", "Millennial Sidus")
q(6327, "Crystalline Immunity", "Chemist Ingo")
q(6329, "Terminite Termination", "Chemist Ingo")
q(6330, "We'll Need Something Sticky...", "Chemist Ingo", nil, "Use the context action at the Viridian Altar after gathering fragments and dew.")
q(6331, "The Ground Beneath Your Feet", "Chemist Ingo", nil, "Finish both of Ingo's preparations, then use the burrow teleporter.")

chapter("windfall", "D", 36, "Auroria / Windfall", "19", "glory")
q(6421, "Medical Defense", "Researcher Naboom", "Researcher Omegus")
q(6439, "Disrupting Power", "Researcher Omegus")
q(6442, "More Scrap for the Pile", "Researcher Hekkel")
q(6466, "Administrative Error", "Researcher Naboom")
q(6540, "Abandoned Tech", "Researcher Hekkel", nil, "Run all three XT-9 tests.")

chapter("glory", "D", 36, "Auroria / Fort Glory", "20")
q(6718, "Refit and Refuel", "Captain Hortenus", nil, "Use the fuel panel, then deploy the bot on a Warbreaker.")
q(6719, "Alloy Allies", "Captain Pingo")
q(6720, "Running Dry", "Captain Arkexa", nil, "Get the ammo case before resupplying the turrets.")
q(6730, "Reply In Kind", "Captain Arkexa")
q(6733, "Exanite Examination", "Ore Sample", "Colonel Trillos")

-- Pickup waypoints generated by tools/guide-pickups.py
book.pickups = {}
local function pickup(world, x, y, z, ...)
    local p = {world=world, x=x, y=y, z=z}
    for _,id in ipairs({...}) do book.pickups[id]=p end
end
pickup(22, -5742.7, -966.3, -727.1, 5943)  -- WL2 6846
pickup(426, 4339.0, -751.8, -5678.8, 3741, 3797)  -- WL2 7727
pickup(22, -5129.6, -932.3, -148.6, 5883)  -- WL2 8574
pickup(22, -961.6, -834.3, -2351.4, 5991, 6032)  -- WL2 9980
pickup(51, 5611.1, -1013.1, -2436.6, 4506, 4507, 4508, 4510)  -- WL2 12330
pickup(51, 3355.3, -817.0, -4885.8, 4525)  -- WL2 12361
pickup(51, 3796.0, -1018.9, -4635.1, 4520)  -- WL2 12399
pickup(51, 5755.4, -868.8, -2531.8, 4665)  -- WL2 12601
pickup(51, 4097.8, -1056.7, -4001.0, 4764, 4780)  -- WL2 12728
pickup(51, 3781.5, -1080.8, -3928.0, 5425)  -- WL2 12872
pickup(51, 5182.5, -887.7, -2302.0, 4926, 5207)  -- WL2 12912
pickup(51, 4600.4, -846.8, -2340.3, 4759, 4765, 4766, 4767, 4925)  -- WL2 12943
pickup(51, 4095.7, -1051.9, -3940.7, 3930)  -- WL2 12976
pickup(51, 4707.5, -871.1, -3002.7, 4799, 4800)  -- WL2 13040
pickup(51, 5084.5, -874.9, -2919.5, 4791)  -- WL2 13146
pickup(51, 4587.6, -1109.6, -4050.9, 4987)  -- WL2 13276
pickup(51, 4629.0, -847.7, -2366.7, 4954)  -- WL2 13408
pickup(51, 4966.1, -1224.7, -4222.9, 4899)  -- WL2 13433
pickup(51, 5657.4, -984.0, -3166.6, 4909)  -- WL2 13497
pickup(51, 5433.6, -996.9, -2789.1, 4929)  -- WL2 13555
pickup(51, 4587.4, -794.4, -2466.0, 4761)  -- WL2 13587
pickup(51, 4105.4, -1053.8, -3931.5, 4713)  -- WL2 15749
pickup(51, 4103.9, -1053.8, -3927.5, 3939)  -- WL2 15773
pickup(51, 4982.1, -870.8, -3776.3, 4846)  -- WL2 15989
pickup(51, 5074.0, -875.5, -3239.5, 4805)  -- WL2 16048
pickup(51, 5293.5, -820.4, -3503.5, 4806)  -- WL2 16053
pickup(22, -4716.2, -910.2, -1553.2, 5512, 5513)  -- WL2 17691
pickup(870, -7662.7, -942.9, -671.9, 5596)  -- WL2 17803
pickup(22, -5535.4, -979.0, -161.8, 5606)  -- WL2 17890
pickup(22, -4750.3, -915.4, -1279.8, 5627, 5628)  -- WL2 18135
pickup(22, -4847.0, -940.5, -1202.3, 5625)  -- WL2 18137
pickup(22, -5176.6, -935.2, -1806.1, 5714)  -- WL2 18378
pickup(22, -5034.0, -1005.5, -2011.9, 5693)  -- WL2 18540
pickup(1387, -3010.5, -960.8, -6068.6, 5857)  -- WL2 19349
pickup(1387, -3493.3, -978.8, -6110.7, 5856)  -- WL2 19477
pickup(22, -5117.2, -977.4, 39.6, 5918, 5919)  -- WL2 19483
pickup(22, -5171.4, -935.7, -108.2, 5925)  -- WL2 19528
pickup(22, -1829.4, -891.3, -2134.6, 3902)  -- WL2 19690
pickup(22, -843.4, -834.8, -2140.6, 5979)  -- WL2 20110
pickup(22, -5147.3, -1150.4, 410.1, 5905, 5993)  -- WL2 20130
pickup(22, -1803.9, -921.3, -1008.1, 6188)  -- WL2 20977
pickup(990, -422.7, -892.9, -3266.2, 6298, 6302, 6303)  -- WL2 21026
pickup(990, -115.7, -926.5, -3472.4, 6310)  -- WL2 21027
pickup(22, -2178.8, -904.7, -803.6, 6313)  -- WL2 21282
pickup(22, -1957.9, -893.0, -942.2, 6324, 6332)  -- WL2 21286
pickup(22, -1540.8, -924.0, -1258.2, 6327, 6329, 6330)  -- WL2 21390
pickup(990, 656.0, -957.6, -3298.5, 6844)  -- WL2 21441
pickup(22, -1958.6, -893.0, -947.9, 6346, 6440)  -- WL2 21656
pickup(22, -1750.2, -939.3, -1194.9, 6421)  -- WL2 22077
pickup(22, -1760.8, -955.1, -1275.1, 6439)  -- WL2 22079
pickup(22, -2892.3, -819.8, -3486.1, 6588)  -- WL2 23348
pickup(22, -2995.4, -816.0, -3471.7, 6593)  -- WL2 23350
pickup(22, -2954.4, -820.5, -3505.7, 6592)  -- WL2 23355
pickup(22, -2470.2, -761.5, -3435.2, 6587)  -- WL2 23359
pickup(51, 1664.1, -910.3, -1857.0, 6660, 6661)  -- WL2 23404
pickup(22, -2255.2, -744.3, -3239.8, 6648, 6649)  -- WL2 23543
pickup(22, -1298.2, -888.8, -1089.7, 6718)  -- WL2 23554
pickup(22, -1027.5, -879.0, -1149.0, 6719)  -- WL2 23555
pickup(22, -1291.9, -889.0, -1017.1, 6720, 6730)  -- WL2 23556
pickup(51, 1028.4, -906.7, -3052.7, 6670, 6671)  -- WL2 23560
pickup(22, -2344.9, -769.8, -3478.3, 6612, 6613)  -- WL2 23597
pickup(22, -1985.0, -650.5, -4165.6, 6681, 6734)  -- WL2 23615
pickup(22, -1537.7, -729.0, -3869.0, 6634, 6636)  -- WL2 23618
pickup(22, -2505.0, -799.3, -3638.1, 6607)  -- WL2 23722
pickup(22, -2944.3, -765.6, -2835.3, 6910, 6911)  -- WL2 25085
pickup(22, -2511.7, -764.6, -2931.4, 6888, 6889, 6892)  -- WL2 25094
pickup(22, -2514.7, -764.9, -2929.7, 6887, 6891)  -- WL2 25095
pickup(22, -2517.1, -698.3, -2650.5, 6893)  -- WL2 25108
pickup(51, 3202.5, -897.7, -2156.1, 6982, 6983)  -- WL2 25139
pickup(51, 3120.2, -859.8, -2082.7, 6989)  -- WL2 25141
pickup(51, 2650.3, -953.3, -1662.3, 6968, 6969, 6970)  -- WL2 25235
pickup(51, 2070.0, -914.6, -1923.1, 6998, 6999, 7000)  -- WL2 25300
pickup(51, 3109.7, -927.2, -2881.2, 6897, 6898)  -- WL2 25301
pickup(22, -2944.0, -856.4, -2603.1, 6878)  -- WL2 25375
pickup(51, 3858.4, -837.5, -2445.1, 6900, 6901)  -- WL2 26042
pickup(22, -2064.3, -907.4, -1473.7, 5615)  -- WL2 26561
pickup(51, 3862.7, -997.7, -3873.0, 4789)  -- WL2 27217
pickup(51, 5132.4, -744.4, -3917.7, 4850, 4851, 5003)  -- WL2 27434
pickup(51, 6241.9, -838.3, -3096.3, 4667)  -- WL2 27777
pickup(990, -474.9, -989.0, -2716.2, 7499, 8804)  -- WL2 28979
pickup(22, -1766.2, -939.5, -1201.5, 6442)  -- WL2 33029
pickup(51, 2764.7, -933.4, -2456.3, 8759)  -- WL2 37046
pickup(22, -2827.2, -1175.2, -2716.4, 8785)  -- WL2 37202
pickup(1387, -2324.2, -976.0, -5111.9, 5864)  -- WL2 38100
pickup(990, -768.4, -904.8, -2275.1, 9113)  -- WL2 41641
pickup(426, 4098.2, -666.0, -5165.1, 9112)  -- WL2 42074
pickup(1387, -3835.7, -980.2, -6053.3, 9126)  -- WL2 42148
pickup(870, -8255.3, -994.7, -240.2, 9127)  -- WL2 42150
pickup(22, -2344.2, -769.7, -3481.7, 6615)  -- WL2 45207
pickup(3460, 1357.6, -493.6, 166.5, 10540, 10541)  -- WL2 52819

-- QuestDirection targets by visible nIndex, including gaps for hidden objectives.
book.destinations = {
    [5618]={
        [0]={world=22, x=-2081.1, y=-1019.1, z=-1675.8},  -- WL2 9329
        [1]={world=22, x=-2063.3, y=-1017.4, z=-1673.7},  -- WL2 9379, Creature2 13279
        [2]={world=22, x=-2062.7, y=-1017.4, z=-1658.8},  -- WL2 9380
    },
    [5620]={
        [0]={world=22, x=-2068.0, y=-1018.4, z=-1480.6},  -- WL2 9318
    },
    [6663]={
        [0]={world=51, x=1648.1, y=-1019.7, z=-2365.6},  -- WL2 23907, Creature2 30992
        [1]={world=51, x=1652.5, y=-1019.4, z=-2359.2},  -- WL2 23907, Creature2 30387
    },
    [8785]={
        [0]={world=22, x=-2986.0, y=-1171.4, z=-2858.3},  -- WL2 37649
        [1]={world=22, x=-2759.5, y=-1154.6, z=-2475.1},  -- WL2 37650
        [4]={world=22, x=-2770.6, y=-1155.0, z=-2809.9},  -- WL2 37625
        [5]={world=22, x=-2768.0, y=-1154.6, z=-2797.0},  -- WL2 37625, Creature2 45980
        turnin={world=22, x=-2827.2, y=-1175.2, z=-2716.4},  -- WL2 37202
    },
}
