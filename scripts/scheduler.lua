-- Only local wake-ups, blocked factories, fluid refills and outstanding deliveries enter this heap.
local Startup = require("scripts.startup")
local Scheduler = {interval=5, idle_interval=120}
local upgrade_on_next_tick
local registered=false
local startup_registered=false
local reservation_registered=false

local function set_timer(enabled)
  if registered==enabled then return end
  registered=enabled
  script.on_nth_tick(Scheduler.interval,enabled and Scheduler.process or nil)
end

local function sync_start_timer()
  local enabled=Startup.has_pending()
  if startup_registered==enabled then return end
  startup_registered=enabled
  script.on_nth_tick(Startup.interval,enabled and Scheduler.release_starts or nil)
end

local function sync_reservation_timer()
  local enabled=Startup.has_reservations()
  if reservation_registered==enabled then return end
  reservation_registered=enabled
  script.on_nth_tick(Startup.start_interval,enabled and Scheduler.release_reservations or nil)
end

local function queue()
  storage.scheduler=storage.scheduler or {heap={},positions={}}
  return storage.scheduler
end
local function before(a,b) return a.tick<b.tick or (a.tick==b.tick and a.id<b.id) end
local function swap(q,a,b)
  q.heap[a],q.heap[b]=q.heap[b],q.heap[a]
  q.positions[q.heap[a].id],q.positions[q.heap[b].id]=a,b
end
local function up(q,i)
  while i>1 do local p=math.floor(i/2)
    if not before(q.heap[i],q.heap[p]) then break end
    swap(q,i,p);i=p
  end
end
local function down(q,i)
  while i*2<=#q.heap do
    local c=i*2
    if c<#q.heap and before(q.heap[c+1],q.heap[c]) then c=c+1 end
    if not before(q.heap[c],q.heap[i]) then break end
    swap(q,i,c);i=c
  end
end
local function remove_wake(id)
  local q=queue();local i=q.positions[id]
  if not i then return end
  local last=table.remove(q.heap);q.positions[id]=nil
  if i<=#q.heap then q.heap[i]=last;q.positions[last.id]=i;up(q,i);down(q,q.positions[last.id]) end
  if #q.heap==0 and not upgrade_on_next_tick then set_timer(false) end
end
function Scheduler.remove(id)
  remove_wake(id)
  Startup.remove(id)
  sync_start_timer()
  sync_reservation_timer()
end

function Scheduler.cancel_start(id)
  Startup.cancel_reservation(id)
  sync_reservation_timer()
end

local function schedule(building,tick,fluid_only,retry_check)
  if building.is_ghost or not building.entity.valid then return end
  local q=queue();local i=q.positions[building.index]
  if i then
    local entry=q.heap[i]
    local old=entry.tick;entry.tick=tick;entry.fluid_only=fluid_only
    entry.retry_check=retry_check
    if tick<old then up(q,i) else down(q,i) end
  else
    i=#q.heap+1
    q.heap[i]={id=building.index,tick=tick,fluid_only=fluid_only,retry_check=retry_check}
    q.positions[building.index]=i;up(q,i)
  end
  set_timer(true)
end

local function schedule_periodic(building,delay,fluid_only,retry_check)
  local slots=math.max(1,math.floor(delay/Scheduler.interval))
  local period=slots*Scheduler.interval
  local phase=(building.index%251%slots)*Scheduler.interval
  local tick=game.tick+1
  schedule(building,tick+(phase-tick)%period,fluid_only,retry_check)
end

function Scheduler.wake(building)
  if not building or building.is_ghost or not building.entity.valid then return end
  local tick=(math.floor(game.tick/Scheduler.interval)+1)*Scheduler.interval
    +(building.index%4)*Scheduler.interval
  local q=queue();local i=q.positions[building.index]
  local queued=i and q.heap[i]
  if not queued or tick<queued.tick or queued.fluid_only or queued.retry_check then
    schedule(building,queued and math.min(tick,queued.tick) or tick)
  end
end
function Scheduler.initialize()
  upgrade_on_next_tick=nil
  storage.scheduler={heap={},positions={}}
  local ids={};for id in pairs(storage.buildings) do ids[#ids+1]=id end;table.sort(ids)
  for _,id in ipairs(ids) do Scheduler.wake(storage.buildings[id]) end
  set_timer(#storage.scheduler.heap>0)
  sync_start_timer()
  sync_reservation_timer()
end
function Scheduler.on_load(upgrade)
  upgrade_on_next_tick=upgrade
  local q=storage.scheduler
  set_timer(upgrade~=nil or (q~=nil and #q.heap>0))
  sync_start_timer()
  sync_reservation_timer()
end

function Scheduler.service(building, allow_start)
  remove_wake(building.index)
  local cycle=building.production and building.production.cycle
  local completed=cycle and cycle.finished
  local retry,queued,delay,retry_check=Crafter.service(building,allow_start)
  if queued then
    Startup.enqueue(building.index)
  else
    Startup.cancel(building.index)
    if delay then schedule_periodic(building,delay,not retry)
    elseif retry then schedule_periodic(building,Scheduler.idle_interval,nil,retry_check) end
  end
  Startup.observe(building,allow_start or completed)
  sync_start_timer()
  if reservation_registered then sync_reservation_timer() end
end

function Scheduler.release_starts(event)
  Startup.process(event.tick,Scheduler.service)
  sync_start_timer()
  sync_reservation_timer()
end

function Scheduler.release_reservations(event)
  Startup.release_due(event.tick,Scheduler.service)
  sync_start_timer()
  sync_reservation_timer()
end

function Scheduler.process(event)
  if upgrade_on_next_tick then
    local upgrade=upgrade_on_next_tick
    upgrade_on_next_tick=nil
    upgrade()
  end
  local q=queue()
  while q.heap[1] and q.heap[1].tick<=event.tick do
    local entry=q.heap[1]
    local id=entry.id
    local building=storage.buildings[id]
    if building and building.entity.valid and not building.is_ghost then
      local cycle=building.production and building.production.cycle
      if entry.fluid_only and not building.paused and cycle and cycle.clock and cycle.clock.valid and not cycle.finished then
        remove_wake(id)
        local delay=Crafter.prefill_fluids(building,cycle,true)
        if delay then schedule_periodic(building,delay,true) end
      elseif entry.retry_check and Crafter.retry_blocked(building,entry.retry_check) then
        schedule(building,event.tick+Scheduler.idle_interval,nil,entry.retry_check)
      else
        Scheduler.service(building)
      end
    else
      Scheduler.remove(id)
    end
  end
  set_timer(#q.heap>0)
end
return Scheduler
