local Management={page_size=10,interval=59}
local Statistics=require("scripts.production-statistics")
local Numbers=require("scripts.gui-numbers")
local FP21=require("scripts.fp-21")
local Mode=require("scripts.operating-mode")
local Output=require("scripts.output-inventory")
local frame_name=mod_prefix.."management"
local prefix=mod_prefix.."manage-"
local bindings_per_tick=20
local statuses={"all","working","paused","blocked","unconfigured","ghost"}
local function L(key,...) return {"super-factory-management."..key,...} end
local function valid(value) return value and value.valid end
local function views() return storage.management_views or {} end
local function sync_timer() script.on_nth_tick(Management.interval,next(views()) and Management.refresh or nil) end
local function preferences(player)
  local pd=storage.playerdata[player.index]
  pd.management=pd.management or {tab="buildings",page=1,search="",status="all",selected={}}
  return pd.management
end
local function owned_building(player,id)
  local b=id and storage.buildings[id]
  if b and valid(b.entity) and b.entity.force.index==player.force.index then return b end
end
local function owned_plan(player,id)
  local f=id and storage.factories[id]
  if f and f.force_index==player.force.index then return f end
end
local function sorted_ids(map,predicate)
  local ids={};for id,value in pairs(map) do if predicate(value) then ids[#ids+1]=id end end
  table.sort(ids);return ids
end
local function label(parent,caption,width)
  local element=parent.add{type="label",caption=caption}
  if width then element.style.width=width;element.style.single_line=false end
  return element
end
local function button(parent,action,caption,tags)
  tags=tags or {};tags.action=prefix..action
  return parent.add{type="button",style="super_factory_management_action",caption=L(caption or action),tags=tags}
end
local function message(view,text,tooltip)
  if view and valid(view.message) then
    view.message.caption=text or ""
    view.message.tooltip=tooltip
  end
end
local function contains(frame,element)
  while element do if element==frame then return true end;element=element.parent end
  return false
end

-- Filter registered buildings by their current status without scanning the map.
function Management.building_ids(player,p)
  local search=string.lower((p.search or ""):match("^%s*(.-)%s*$"))
  local building_id=tonumber(search:match("^#?(%d+)$"))
  return sorted_ids(storage.buildings,function(b)
    if not valid(b.entity) or b.entity.force.index~=player.force.index then return false end
    if p.surface and b.entity.surface.index~=p.surface then return false end
    if p.plan_filter and b.factory_index~=p.plan_filter then return false end
    local status=Information.status(b)
    if p.status=="blocked" then
      if status=="working" or status=="paused" or status=="unconfigured" or status=="ghost" then return false end
    elseif p.status and p.status~="all" and status~=p.status then return false end
    if search=="" then return true end
    if building_id then return b.index==building_id end
    local f=storage.factories[b.factory_index]
    local text=b.index.." "..(f and f.export.name or "").." "..b.entity.surface.name
    return string.find(string.lower(text),search,1,true)~=nil
  end)
end
function Management.plan_ids(player,search)
  search=string.lower((search or ""):match("^%s*(.-)%s*$"))
  local plan_id=tonumber(search:match("^#(%d+)$"))
  return sorted_ids(storage.factories,function(f)
    if f.force_index~=player.force.index then return false end
    if plan_id then return f.index==plan_id end
    return search=="" or string.find(string.lower(f.index.." "..f.export.name),search,1,true)
  end)
end

function Management.plan_search_field(parent,width,text)
  local row=parent.add{type="flow"}
  row.style.width=width;row.style.vertical_align="center"
  label(row,L("plan-search"))
  local input=row.add{type="textfield",text=text or "",tooltip=L("plan-search-help"),tags={action=mod_prefix.."plan-search"}}
  input.style.minimal_width=0;input.style.horizontally_stretchable=true
  return input
end

function Management.bind(player,building_id,plan_id)
  local building=owned_building(player,building_id)
  if not building or (plan_id and not owned_plan(player,plan_id)) then return false,L("not-owned") end
  return Buildings.set_factory_index(building,plan_id)
end

local function binding_job(player_index)
  for _,job in ipairs(storage.management_binding_jobs or {}) do
    if job.player_index==player_index then return job end
  end
end

local function bind_one(job,entry,player)
  local id=entry.id
  local b=player and owned_building(player,id)
  local ok,reason
  if not b then
    reason=L("not-owned")
  elseif b.factory_index~=entry.factory_index or entry.multiplier and entry.multiplier~=Mode.multiplier(b.operating_parameters)
    or entry.module_revision~=nil and entry.module_revision~=(b.module_revision or 0) then
    reason=L("bulk-binding-changed")
  else
    ok,reason=Buildings.set_factory_index(b,job.plan_id,true)
    if ok and entry.factory_index~=b.factory_index then job.changed=true end
  end
  if ok then
    job.selected[id]=nil
    job.done=job.done+1
    return
  end

  job.skipped=job.skipped+1
  reason=reason or L("binding-failed")
  local key=type(reason)=="table" and reason[1] or reason
  local group=job.by_key[key]
  if not group then
    group={count=0,id=id,reason=reason}
    job.by_key[key]=group
    job.reasons[#job.reasons+1]=group
  end
  group.count=group.count+1
end

local function binding_result(job)
  local result=L("bulk-binding-result",job.done,job.skipped)
  local reasons=job.reasons
  if #reasons==0 then return result end
  local first=reasons[1]
  result={"",result," ",L("bulk-binding-example",first.id,first.reason)}
  local tooltip={""}
  -- LocalisedString accepts at most 20 parameters.
  for i=1,math.min(#reasons,19) do
    local group=reasons[i]
    tooltip[#tooltip+1]=L("bulk-binding-reason",group.count,group.id,group.reason)
  end
  if #reasons>19 then tooltip[#tooltip+1]=L("bulk-binding-more",#reasons-19) end
  return result,tooltip
end

function Management.set_mode(player,building_id,parameters)
  local building=owned_building(player,building_id)
  if not building then return false,L("not-owned") end
  return Buildings.set_operating_parameters(building,parameters)
end
function Management.pause_selected(player,selected,paused)
  local done,skipped=0,0
  local ids=sorted_ids(selected,function(value) return value==true end)
  for _,id in ipairs(ids) do
    local b=owned_building(player,id)
    if b and not b.is_ghost and (paused or owned_plan(player,b.factory_index)) then
      -- Repeated Pause/Resume is idempotent; it must not discard elapsed work.
      if b.paused~=paused then Buildings.set_paused(b,paused) end
      done=done+1
    else skipped=skipped+1 end
  end
  return done,skipped
end

function Management.finish_selected(player,selected)
  local done,skipped=0,0
  for _,id in ipairs(sorted_ids(selected,function(value) return value==true end)) do
    local b=owned_building(player,id)
    if b and not b.is_ghost then Buildings.finish_then_pause(b);done=done+1
    else skipped=skipped+1 end
  end
  return done,skipped
end

function Management.close(player_index)
  local view=views()[player_index]
  if not view then return end
  storage.management_views[player_index]=nil
  local player=game.get_player(player_index)
  if player and player.opened==view.frame then player.opened=nil end
  if valid(view.frame) then view.frame.destroy() end
  sync_timer()
end

local function plan_items(player,query)
  local plans=Management.plan_ids(player,query)
  local no_matches=#plans==0 and query and query:find("%S")
  local ids,items={false},{L(no_matches and "no-matching-plans" or "choose-plan")}
  for _,id in ipairs(plans) do
    local f=storage.factories[id];ids[#ids+1]=id
    items[#items+1]=L("plan-option",id,f.revision,f.export.name)
  end
  return ids,items
end
local function index_of(list,value)
  for i,v in ipairs(list) do if v==value then return i end end
  return 1
end
local function surface_items(player)
  local ids,items,surfaces={false},{L("all-surfaces")},{}
  for _,id in ipairs(Management.building_ids(player,{status="all"})) do
    local surface=storage.buildings[id].entity.surface;surfaces[surface.index]=surface.name
  end
  for _,id in ipairs(sorted_ids(surfaces,function() return true end)) do ids[#ids+1]=id;items[#items+1]=surfaces[id] end
  return ids,items
end

local ui_revision=13
local muted={0.75,0.75,0.7}
local warning={1,0.72,0.3}
local ICON_W,STATUS_W,RATE_W,CHECK_W=40,118,86,26
local function has_leading_icon(text)
  return type(text)=="string" and text:match("^%s*%[[%a%-]+=")~=nil
end
local function building_tier(b)
  local name=valid(b.entity) and get_entity_name(b.entity)
  return (name and mod.container_name_to_tier[name]) or 1
end
local function building_spec(b)
  local key=({"small","medium","large"})[building_tier(b)] or "small"
  return L("spec-"..key)
end
local function building_coords(b)
  local pos=b.entity.position
  return string.format("(%d, %d)",math.floor(pos.x),math.floor(pos.y))
end
local function building_entity_caption(b)
  local name=get_entity_name(b.entity)
  local proto=prototypes.entity[name]
  return proto and proto.localised_name or name
end
local function building_sprite(b)
  local path="item/"..get_entity_name(b.entity)
  return helpers.is_valid_sprite_path(path) and path or "utility/questionmark"
end
local function plan_location_caption(f)
  local loc=f and f.export and f.export.space_location
  if not loc or loc=="" then return {"super-factory-panel.any-location"} end
  local sl=prototypes.space_location and prototypes.space_location[loc]
  if sl and sl.localised_name then return sl.localised_name end
  local sf=prototypes.surface and prototypes.surface[loc]
  if sf and sf.localised_name then return sf.localised_name end
  return loc
end
local function heading(parent,caption,width)
  local e=label(parent,caption,width);e.style.font="default-semibold";return e
end
local function item_name(item)
  local proto=(item.type=="fluid" and prototypes.fluid or prototypes.item)[item.name]
  local caption=proto and proto.localised_name or item.name
  if item.quality and item.quality~="normal" then
    local quality=prototypes.quality[item.quality]
    caption={"",caption," (",quality and quality.localised_name or item.quality,")"}
  end
  return caption
end
local function product_sprite(item)
  if item and (item.type=="fluid" and prototypes.fluid or prototypes.item)[item.name] then
    return (item.type=="fluid" and "fluid/" or "item/")..item.name
  end
  return "utility/questionmark"
end
local function surface_name(entity)
  local planet=entity.surface.planet
  return planet and planet.valid and planet.prototype.localised_name or entity.surface.name
end
local status_groups={
  ["missing-equipment"]="equipment",["equipment-slot-blocked"]="equipment",
  ["missing-ingredient"]="ingredients",["input-transfer-incomplete"]="ingredients",
  ["fluid-temperature"]="ingredients",["no-power"]="power",["waiting-start"]="waiting-start",
  ["item-output-full"]="output",["fluid-output-full"]="output",["output-unavailable"]="output",
  ["fluid-disconnected"]="fluid",["fluid-port-unconfigured"]="fluid",
  ["fluid-port-ambiguous"]="fluid",["fluid-output-conflict"]="fluid",
  ["invalid-plan"]="plan",["invalid-mode"]="mode",["unconfigured"]="unconfigured",
  working="working",paused="paused",ghost="ghost",
}
local function status_group(b) return status_groups[Information.status(b)] or "blocked" end
local status_icons={
  working="status_working",paused="status_inactive",unconfigured="status_inactive",ghost="status_inactive",
  power="status_not_working",plan="status_not_working",
}
local function short_status(b)
  local status=Information.status(b);local group=status_group(b)
  local key,icon="short-"..group,status_icons[group] or "status_yellow"
  if status=="working" and b.production.stop_after_cycle then key,icon="short-finishing","status_yellow"
  elseif status=="missing-ingredient" then key="short-missing-ingredient"
  elseif status=="missing-equipment" then key="short-missing-equipment" end
  return {"","[img=utility/"..icon.."] ",L(key)}
end
local function status_colour(group)
  if group=="working" then return {0.55,0.9,0.5} end
  if group=="paused" or group=="unconfigured" or group=="ghost" then return muted end
  return warning
end
local function row_labels(parent,width)
  local flow=parent.add{type="flow",direction="vertical",ignored_by_interaction=true}
  flow.style.vertical_spacing=1
  local title=flow.add{type="label",caption="",ignored_by_interaction=true}
  title.style.width=width-16;title.style.single_line=true;title.style.font="default-semibold"
  local subtitle=flow.add{type="label",caption="",ignored_by_interaction=true}
  subtitle.style.width=width-16;subtitle.style.single_line=true;subtitle.style.font="default-small";subtitle.style.font_color=muted
  return title,subtitle
end
local function section(parent,title,width)
  local line=parent.add{type="line",direction="horizontal"}
  line.style.top_margin=8;line.style.bottom_margin=2
  local e=parent.add{type="label",caption=title,style="caption_label"}
  if width then e.style.maximal_width=width;e.style.single_line=false end
  return e
end
local function muted_label(parent,caption,width)
  local e=label(parent,caption,width);e.style.font_color=muted;return e
end
local function button_row(parent,width)
  local flow=parent.add{type="flow",direction="horizontal"}
  flow.style.horizontal_spacing=4;flow.style.top_margin=4
  return flow,function(...)
    local buttons={...};local each=math.floor((width-4*(#buttons-1))/#buttons)
    for _,e in ipairs(buttons) do e.style.width=each end
  end
end
local function kv_table(parent,width)
  local t=parent.add{type="table",column_count=2}
  t.style.horizontal_spacing=12;t.style.vertical_spacing=4;t.style.top_margin=4
  return t,math.min(140,math.floor(width*0.34))
end
local function kv(t,key_w,width,key,value,tooltip)
  local k=t.add{type="label",caption=key,tooltip=tooltip}
  k.style.width=key_w;k.style.font_color=muted
  local v=t.add{type="label",caption=value,tooltip=tooltip}
  v.style.maximal_width=width-key_w-12;v.style.single_line=false
  return v
end
local function materials(parent,title,rows,rate,width)
  if #rows==0 then return end
  section(parent,L(title),width)
  local value_w=76
  local t=parent.add{type="table",column_count=2}
  t.style.horizontal_spacing=8;t.style.vertical_spacing=2;t.style.top_margin=2
  t.style.column_alignments[2]="right"
  for _,item in ipairs(rows) do
    local suffix=""
    if item.temperature then suffix=" @ "..Numbers.detail(item.temperature).." °C"
    elseif item.minimum_temperature then suffix=" @ "..Numbers.detail(item.minimum_temperature).."–"..Numbers.detail(item.maximum_temperature).." °C" end
    local caption={"","[img=",product_sprite(item),"] ",item_name(item),suffix}
    local name=t.add{type="label",caption=caption,tooltip=caption}
    name.style.width=width-value_w-8;name.style.single_line=false
    local amount=rate and item.rate*60 or item.count
    local value=t.add{type="label",caption=Numbers.compact(amount),tooltip=Numbers.detail(amount)}
    value.style.width=value_w;value.style.horizontal_align="right";value.style.font="default-semibold"
  end
end
local function set_heading(view,caption)
  if valid(view.detail_heading) then view.detail_heading.caption=caption end
end
local function plan_title(f)
  local product=Factories.primary_product(f)
  return has_leading_icon(f.export.name) and f.export.name or {"","[img=",product_sprite(product),"] ",f.export.name}
end
local function detail_visibility(view,p)
  local detail=p.tab=="plans" and p.plan_id~=nil or p.tab=="buildings" and p.binding_id~=nil
  view.list.visible=not (view.compact and p.detail_open and detail)
  view.detail_container.visible=not view.compact or p.detail_open and detail
  view.back.visible=view.compact and p.detail_open and detail
end

local function can_delete(f)
  return f.count==0 and (f.packed_count or 0)==0
end

local function clear_delete_confirmation(view)
  if valid(view.delete_prompt) then view.delete_prompt.destroy() end
  view.pending_delete,view.delete_prompt,view.delete_question,view.delete_confirm=nil,nil,nil,nil
end

local function begin_delete_confirmation(view,f)
  if not can_delete(f) or valid(view.delete_prompt) then return end
  view.pending_delete={id=f.index,revision=f.revision,force_index=f.force_index}
  local w=view.detail_width
  view.delete_prompt=view.delete_area.add{type="flow",direction="vertical"}
  view.delete_question=label(view.delete_prompt,L("delete-question",f.export.name,f.index,f.revision),w)
  local actions,share=button_row(view.delete_prompt,w)
  view.delete_confirm=button(actions,"delete-confirm")
  view.delete_confirm.style="super_factory_management_red"
  share(view.delete_confirm,button(actions,"delete-cancel"))
  view.delete.enabled=false
  view.detail.scroll_to_element(view.delete_prompt)
end

local function plan_details(view,player)
  clear_delete_confirmation(view)
  view.detail.clear()
  view.detail_title,view.detail_counts,view.detail_bind_hint,view.plan_buildings_btn,view.delete,view.detail_validation=nil,nil,nil,nil,nil,nil
  view.rename,view.delete_area=nil,nil
  local p=preferences(player);local f=owned_plan(player,p.plan_id);local w=view.detail_width
  detail_visibility(view,p)
  set_heading(view,L("plan-detail-heading"))
  if not f then muted_label(view.detail,L("select-plan"),w);return end
  local d=f.definition
  view.detail_title=valid(view.detail_heading) and view.detail_heading or nil
  set_heading(view,plan_title(f))
  muted_label(view.detail,L("plan-ver",f.index,f.revision),w)
  view.detail_validation=label(view.detail,f.validation_error or "",w)
  view.detail_validation.visible=f.validation_error~=nil
  view.detail_validation.style.font_color={1,0.6,0.3}

  local facts,key_w=kv_table(view.detail,w)
  view.detail_counts=kv(facts,key_w,w,L("kv-bound"),L("references",f.count,f.packed_count or 0))
  kv(facts,key_w,w,L("kv-power"),Numbers.power(d.power_watts),Numbers.detail(d.power_watts).." W")
  local pollution_per_minute=d.pollution_per_second*60
  kv(facts,key_w,w,L("kv-pollution"),L("per-minute",Numbers.compact(pollution_per_minute)),
    L("per-minute",Numbers.detail(pollution_per_minute)))
  local imported=d.import_settings or {}
  local emissions=imported.calculate_emissions
  local multiplier=imported.machine_multiplier and L("import-multiplier",imported.machine_multiplier)
    or L("import-setting-unknown")
  kv(facts,key_w,w,L("kv-import-settings"),L("import-settings",multiplier,
    L(emissions==nil and "import-setting-unknown" or (emissions and "import-emissions-on" or "import-emissions-off"))))
  local default_tier,default_reason,layout=Mode.recommend(f,Mode.defaults())
  if layout then
    kv(facts,key_w,w,L("kv-ports"),L("plan-ports",layout.required_inlets,layout.required_outlets))
  end
  if not f.validation_error then
    local size=default_tier and L("plan-fit-"..({"small","medium","large"})[default_tier]) or default_reason
    local summary=layout and L("plan-input-slots",layout.required_slots,layout.output_slots,size) or size
    kv(facts,key_w,w,L("kv-input-slots"),summary)
  end
  view.plan_base=f.crafting
  view.plan_error=f.validation_error
  kv(facts,key_w,w,L("kv-scope"),plan_location_caption(f))
  for _,condition in ipairs(d.surface_conditions or {}) do
    local property=prototypes.surface_property and prototypes.surface_property[condition.property]
    kv(facts,key_w,w,property and property.localised_name or condition.property,
      Numbers.detail(condition.min or 0).." – "..Numbers.detail(condition.max or 0))
  end
  kv(facts,key_w,w,L("kv-family"),"#"..(f.family_index or f.index),L("family-help"))

  view.detail_bind_hint=label(view.detail,L("zero-bind-hint"),w)
  view.detail_bind_hint.style.font_color={0.88,0.88,0.78};view.detail_bind_hint.style.top_margin=6
  view.detail_bind_hint.visible=f.count==0
  local pick=button(view.detail,"pick-factory")
  pick.style.width=w
  pick.enabled=default_tier~=nil
  pick.tooltip=default_reason or L("pick-factory-help")
  view.plan_buildings_btn=button(view.detail,"plan-buildings")
  view.plan_buildings_btn.caption=f.count>0 and L("plan-buildings",f.count) or L("plan-go-bind")
  view.plan_buildings_btn.style.width=w;view.plan_buildings_btn.style.top_margin=6

  section(view.detail,L("plan-settings"),w)
  local rename=view.detail.add{type="flow",direction="horizontal"}
  rename.style.horizontal_spacing=4;rename.style.vertical_align="center";rename.style.top_margin=4
  view.rename=rename.add{type="textfield",text=f.export.name,tags={action=prefix.."rename-field"}}
  local rename_button=button(rename,"rename")
  rename_button.style.width=96
  view.rename.style.width=w-100
  local edit,share=button_row(view.detail,w)
  local copy=button(edit,"copy")
  view.delete=button(edit,"delete");view.delete.style="super_factory_management_red"
  share(copy,view.delete)
  view.delete.enabled=can_delete(f)
  view.delete.tooltip=L("delete-help")
  view.delete_area=view.detail.add{type="flow",direction="vertical"}
  local version,share_version=button_row(view.detail,w)
  share_version(button(version,"new-version"))

  materials(view.detail,"planned-output",d.products,true,w)
  materials(view.detail,"planned-byproduct",d.byproducts,true,w)
  materials(view.detail,"planned-input",d.ingredients,true,w)
  materials(view.detail,"equipment",d.equipment,false,w)
  materials(view.detail,"modules",d.modules,false,w)
end

local function rate(view,b,tick)
  local factory=storage.factories[b.factory_index]
  if not factory or b.is_ghost then return nil,{},0 end
  local multiplier=Mode.multiplier(b.operating_parameters)
  local outputs=Information.output_rows(b,Mode.projected_work(b,factory),b.production and b.production.cycle)
  local sample=view.samples[b.index]
  if not sample or sample.statistics~=b.production_statistics or sample.multiplier~=multiplier or sample.factory~=b.factory_index
    or sample.module_revision~=b.module_revision then
    sample={tick=tick,statistics=b.production_statistics,multiplier=multiplier,factory=b.factory_index,
      module_revision=b.module_revision,products={}}
    for _,row in ipairs(outputs) do sample.products[row.key]=Statistics.total(b,row) end
    view.samples[b.index]=sample
  end
  local measured,products=nil,{}
  local primary=Factories.primary_product(factory)
  local primary_key=primary and Statistics.key(primary)
  for _,row in ipairs(outputs) do
    local actual=tick>sample.tick and (Statistics.total(b,row)-(sample.products[row.key] or 0))*3600/(tick-sample.tick) or nil
    if actual and row.target>0 and (not measured or row.key==primary_key) then measured=actual/row.target end
    products[#products+1]={item=row,actual=actual,target=row.target}
  end
  return measured,products,tick-sample.tick
end
local function rate_caption(b,measured)
  if b.is_ghost or not storage.factories[b.factory_index] then return "—" end
  if not measured then return L("sampling") end
  if measured==0 and Information.status(b)=="working" and b.production.cycle then return L("first-cycle") end
  return Numbers.decimal(measured*100).."%"
end
local function update_row(view,player,row,tick)
  local b=owned_building(player,row.id)
  if not b then return false end
  if not b.is_ghost and (not b.output_label or not b.output_label.valid or b.output_label.type~="rectangle") then
    Output.ensure_marker(b)
  end
  local f=owned_plan(player,b.factory_index);local item=Factories.primary_product(f)
  local spec=building_spec(b);local coords=building_coords(b);local surface=surface_name(b.entity)
  if f then
    local multiplier=Mode.caption(b.operating_parameters)
    row.title.caption={"",f.export.name," · ",L("plan-ver-short",f.index,f.revision)}
    row.subtitle.caption=L("building-sub-bound",b.index,surface,coords,spec,multiplier)
    row.plan.tooltip={"",L("building-id",b.index)," · ",spec," · ",multiplier,"\n",surface," ",coords,"\n",L("plan-ver",f.index,f.revision)," · ",f.export.name}
  else
    row.title.caption={"",L("unbound")," · ",spec}
    row.subtitle.caption=L("building-sub-unbound",b.index,surface,coords)
    row.plan.tooltip={"",L("building-id",b.index)," · ",spec,"\n",surface," ",coords,"\n",L("unbound")}
  end
  row.icon.sprite=f and product_sprite(item) or building_sprite(b)
  row.status.caption=short_status(b);row.status.tooltip=Information.status_caption(b)
  local measured,products,elapsed_ticks=rate(view,b,tick)
  row.rate.caption=rate_caption(b,measured);row.rate.tooltip=L("rate-help")
  view.rates[b.index]={measured=measured,products=products,elapsed_ticks=elapsed_ticks}
  local p=preferences(player);row.check.state=p.selected[b.index]==true
  local selected=p.binding_id==b.index
  row.title.style.font_color=selected and {1,0.8,0.4} or {0.92,0.92,0.88}
  row.status.style.font_color=selected and {1,0.8,0.4} or status_colour(status_group(b))
  row.rate.style.font_color=selected and {1,0.8,0.4} or (measured and {0.92,0.92,0.88} or muted)
  for _,element in ipairs({row.plan,row.icon,row.status,row.rate}) do element.toggled=selected end
  return true
end
local function show_binding_preview(view,player)
  if not view.binding_editor.visible then return end
  local building=owned_building(player,view.target)
  if not building then return end
  local candidate=owned_plan(player,view.plan_ids[view.plan.selected_index])
  Information.show_binding_preview(view,building,candidate,view.apply,"")
end
local function sync_detail_plans(view,player,chosen)
  local query=view.plan_search.text
  view.plan_ids,view.plan.items=plan_items(player,query)
  local index=index_of(view.plan_ids,chosen)
  if index==1 and query:find("%S") and #view.plan_ids==2 then index=2 end
  view.plan.selected_index=index
  view.plan.enabled=#view.plan_ids>1
  show_binding_preview(view,player)
  view.detail_plan_revision=storage.management_revision or 0
end
local function building_details(view,player,b,draft)
  view.detail.clear();view.target=b and b.index;view.target_factory=b and b.factory_index
  view.plan_search,view.plan,view.multiplier_editor=nil,nil,nil
  view.building_title=valid(view.detail_heading) and view.detail_heading or nil
  set_heading(view,L("building-detail-heading"))
  if not b then muted_label(view.detail,L("choose-building"),view.detail_width);return end
  if not view.binding_snapshot or view.binding_snapshot.target~=b.index then Information.remember_binding(view,b) end
  local p=preferences(player);local w=view.detail_width
  if not view.building_title then view.building_title=heading(view.detail,"",w) end
  view.location=muted_label(view.detail,"",w)
  view.building_status=heading(view.detail,"",w);view.building_status.style.top_margin=4
  view.status_help=label(view.detail,"",w)
  local actions,share=button_row(view.detail,w)
  view.toggle_pause=button(actions,"toggle-pause","resume-one")
  view.toggle_pause_style=nil
  view.finish_one=button(actions,"finish-one","finish-one")
  share(view.toggle_pause,view.finish_one)
  local tools,share_tools=button_row(view.detail,w)
  local locate=button(tools,"locate","locate",{id=b.index})
  view.details=button(tools,"details","inventory-details")
  share_tools(locate,view.details)

  section(view.detail,L("current-plan"),w)
  local current=view.detail.add{type="flow",direction="horizontal"}
  current.style.vertical_align="center";current.style.horizontal_spacing=8;current.style.width=w
  view.current_plan=current.add{type="label",caption=""}
  view.current_plan.style.font="default-semibold";view.current_plan.style.single_line=false
  view.current_plan.style.maximal_width=w-150
  current.add{type="empty-widget"}.style.horizontally_stretchable=true
  view.binding_toggle=button(current,"toggle-binding","change-plan")
  view.binding_editor=view.detail.add{type="flow",direction="vertical",visible=(p.binding_open==true or b.factory_index==nil)}
  view.binding_editor.style.top_margin=4;view.binding_editor.style.vertical_spacing=4
  view.plan_search=Management.plan_search_field(view.binding_editor,w)
  view.plan=view.binding_editor.add{type="drop-down"}
  view.plan.style.width=w
  view.plan_preview=muted_label(view.binding_editor,"",w)
  local bind_actions,share_bind=button_row(view.binding_editor,w)
  view.apply=button(bind_actions,"bind");view.apply.style="super_factory_management_green"
  view.unbind=button(bind_actions,"unbind")
  share_bind(view.apply,view.unbind)
  view.unbind.enabled=b.factory_index~=nil
  sync_detail_plans(view,player,b.factory_index)

  section(view.detail,L("actual-rate"),w)
  view.utilization=heading(view.detail,"",w);view.utilization.tooltip=L("rate-help")
  view.utilization_bar=view.detail.add{type="progressbar",value=0,tooltip=L("rate-help")}
  view.utilization_bar.style.width=w;view.utilization_bar.style.top_margin=2
  view.output_rates=view.detail.add{type="table",column_count=3}
  view.output_rates.style.horizontal_spacing=8;view.output_rates.style.vertical_spacing=2;view.output_rates.style.top_margin=6
  view.output_rates.style.column_alignments[2]="right";view.output_rates.style.column_alignments[3]="right"
  view.output_fields={}
  local note=muted_label(view.detail,L("sample-note"),w);note.style.font="default-small";note.style.top_margin=4
  view.power_note=muted_label(view.detail,"",w)
  view.mode_note=muted_label(view.detail,"",w)

  local line=view.detail.add{type="line",direction="horizontal"};line.style.top_margin=8;line.style.bottom_margin=4
  view.advanced_toggle=button(view.detail,"toggle-advanced","advanced-show")
  view.advanced_toggle.style.width=w
  view.advanced=view.detail.add{type="flow",direction="vertical",visible=p.advanced==true and b.factory_index~=nil}
  view.advanced.style.top_margin=4;view.advanced.style.vertical_spacing=4
  if view.advanced.visible then
    view.multiplier_editor=Information.create_multiplier_editor(view.advanced,w,b,draft)
  end
end
local function update_details(view,player)
  local p=preferences(player);local b=owned_building(player,p.binding_id)
  if view.target~=(b and b.index) or view.target_factory~=(b and b.factory_index) or not view.detail_built then
    local draft=b and view.target==b.index and Information.multiplier_draft(view.multiplier_editor)
    building_details(view,player,b,draft);view.detail_built=true
  elseif b and view.detail_plan_revision~=(storage.management_revision or 0) then
    sync_detail_plans(view,player,view.plan_ids[view.plan.selected_index])
  end
  detail_visibility(view,p)
  if not b then return end
  show_binding_preview(view,player)
  local f=owned_plan(player,b.factory_index);local group=status_group(b)
  view.building_title.caption=L("building-detail-title",b.index,building_entity_caption(b),building_spec(b))
  view.location.caption=L("location-coords",surface_name(b.entity),building_coords(b))
  view.building_status.caption=short_status(b)
  view.building_status.style.font_color=status_colour(group)
  local routine=group=="working" or group=="paused" or group=="ghost" or group=="unconfigured" or group=="waiting-start"
  view.status_help.caption=routine and L("help-"..group) or {"",Information.status_caption(b),"\n",L("help-"..group)}
  view.status_help.style.font_color=routine and muted or {1,1,1}
  view.toggle_pause.caption=L(b.paused and "resume-one" or "pause-one")
  local pause_style=b.paused and "super_factory_management_green" or "super_factory_management_action"
  if view.toggle_pause_style~=pause_style then
    local width=view.toggle_pause.style.minimal_width
    view.toggle_pause.style=pause_style;view.toggle_pause.style.width=width;view.toggle_pause_style=pause_style
  end
  view.toggle_pause.enabled=not b.is_ghost and f~=nil
  view.details.enabled=not b.is_ghost;view.finish_one.visible=not b.is_ghost and not b.paused
  view.current_plan.caption=f and {"",plan_title(f),"\n",L("plan-ver",f.index,f.revision)} or L("unbound")
  view.current_plan.style.font_color=f and {1,1,1} or warning
  view.binding_toggle.caption=L(f and "change-plan" or "choose-plan-btn")
  view.unbind.enabled=f~=nil
  view.advanced_toggle.visible=f~=nil
  view.advanced_toggle.caption={"",L(p.advanced and "advanced-hide" or "advanced-show")," · ",Mode.caption(b.operating_parameters)}
  if view.advanced.visible then Information.check_multiplier_editor(view.multiplier_editor,b) end
  local data=view.rates[b.index]
  if not data then local measured,products,elapsed_ticks=rate(view,b,game.tick);data={measured=measured,products=products,elapsed_ticks=elapsed_ticks} end
  local rate_text=rate_caption(b,data.measured)
  local elapsed_sec=math.max(0,math.floor((data.elapsed_ticks or 0)/60))
  view.utilization.caption=data.measured and L("rate-window",rate_text,elapsed_sec) or rate_text
  view.utilization_bar.value=math.min(1,math.max(0,data.measured or 0))
  if #view.output_fields~=#data.products then
    view.output_rates.clear();view.output_fields={}
    local value_w=78;local name_w=view.detail_width-2*value_w-16
    for i,caption in ipairs({L("rate-col-product"),L("rate-col-observed"),L("rate-col-target")}) do
      local header=view.output_rates.add{type="label",caption=caption}
      header.style.font="default-semibold";header.style.font_color=muted
      if i==1 then header.style.width=name_w else header.style.width=value_w;header.style.horizontal_align="right" end
    end
    for _ in ipairs(data.products) do
      local name=view.output_rates.add{type="label",caption=""}
      name.style.width=name_w;name.style.single_line=false
      local actual=view.output_rates.add{type="label",caption=""}
      actual.style.width=value_w;actual.style.horizontal_align="right";actual.style.font="default-semibold"
      local target=view.output_rates.add{type="label",caption=""}
      target.style.width=value_w;target.style.horizontal_align="right";target.style.font_color=muted
      view.output_fields[#view.output_fields+1]={name=name,actual=actual,target=target}
    end
  end
  for i,row in ipairs(data.products) do
    local fields=view.output_fields[i]
    fields.name.caption={"","[img=",product_sprite(row.item),"] ",item_name(row.item)}
    fields.actual.caption=row.actual and Numbers.compact(row.actual) or "—"
    fields.actual.tooltip=row.actual and Numbers.detail(row.actual) or nil
    fields.target.caption=row.target and Numbers.compact(row.target) or "—"
    fields.target.tooltip=row.target and Numbers.detail(row.target) or nil
  end
  view.mode_note.visible=f~=nil
  view.power_note.visible=f~=nil and not b.is_ghost
  if f then
    view.mode_note.caption=Information.batch_note(b)
    if view.power_note.visible then
      local state=b.production
      local work=Mode.projected_work(b,f)
      local target=work and work.power
      local current=not b.paused and state and state.last_power or 0
      local rated=state and state.cycle and state.cycle.power or target
      view.power_note.caption=L("power-summary",Numbers.power(current),rated and Numbers.power(rated) or "—",target and Numbers.power(target) or "—")
    end
  end
end
local function render_rows(view,player,rebuild,filtered_ids)
  local p=preferences(player)
  view.rates={}
  if rebuild then
    if view.surface and view.surface_revision~=(storage.management_revision or 0) then
      view.surface_revision=storage.management_revision or 0
      view.surface_ids,view.surface.items=surface_items(player)
      view.surface.selected_index=index_of(view.surface_ids,p.surface);p.surface=view.surface_ids[view.surface.selected_index] or nil
    end
    view.ids=filtered_ids or (p.tab=="plans" and Management.plan_ids(player,p.search) or Management.building_ids(player,p))
    view.status_revision=storage.management_status_revision or 0
    view.status_filter=p.status
    local pages=math.max(1,math.ceil(#view.ids/Management.page_size));p.page=math.max(1,math.min(p.page,pages))
    view.page.caption=L("page",p.page,pages,#view.ids);view.pager.visible=pages>1
    view.previous.enabled=p.page>1;view.next.enabled=p.page<pages
    view.count.caption=L("result-count",#view.ids)
    local first=(p.page-1)*Management.page_size+1
    local last=math.min(p.page*Management.page_size,#view.ids)
    local target=p.tab=="plans" and "plan_id" or "binding_id"
    local visible={}
    for i=first,last do visible[view.ids[i]]=true end
    if not visible[p[target]] then p[target]=view.ids[first] end
    view.visible_ids=visible
    view.rows.clear();view.widgets={};local current={}
    for i=first,last do
      local id=view.ids[i]
      local flow=view.rows.add{type="flow"};flow.style.horizontal_spacing=0;flow.style.vertical_align="center"
      local action=p.tab=="plans" and "plan-details" or "configure"
      if p.tab=="plans" then
        local f=storage.factories[id];local product=Factories.primary_product(f)
        local select=button(flow,action,"plans",{id=id});select.style="super_factory_management_name"
        select.style.width=view.list_width-20
        select.caption=""
        local title,subtitle=row_labels(select,view.list_width-20)
        title.caption=has_leading_icon(f.export.name) and f.export.name or {"","[img=",product_sprite(product),"] ",f.export.name}
        subtitle.caption=L("plan-row",f.index,f.revision,f.count)
        select.toggled=p.plan_id==id;select.tooltip=f.export.name
        view.widgets[#view.widgets+1]={id=id,select=select,title=title,subtitle=subtitle}
      else
        local row={id=id}
        local plan_w=view.list_width-20-ICON_W-STATUS_W-RATE_W-(p.bulk and CHECK_W or 0)
        row.check=flow.add{type="checkbox",state=p.selected[id]==true,caption="",visible=p.bulk==true,tags={action=prefix.."select",id=id}}
        row.check.style.width=CHECK_W
        row.icon=flow.add{type="sprite-button",style="super_factory_management_icon",sprite="utility/questionmark",tags={action=prefix..action,id=id}}
        row.plan=button(flow,action,"unbound",{id=id});row.plan.style="super_factory_management_name";row.plan.caption=""
        row.plan.style.width=plan_w
        row.title,row.subtitle=row_labels(row.plan,plan_w)
        row.status=button(flow,action,"status",{id=id});row.status.style="super_factory_management_row";row.status.style.width=STATUS_W
        row.rate=button(flow,action,"actual-rate",{id=id});row.rate.style="super_factory_management_rate"
        view.widgets[#view.widgets+1]=row;current[id]=true
        update_row(view,player,row,game.tick)
      end
    end
    for id in pairs(view.samples) do if not current[id] and id~=p.binding_id then view.samples[id]=nil end end
    if #view.ids==0 then muted_label(view.rows,L("empty"),view.list_width-24) end
    view.revision=storage.management_revision or 0
  elseif p.tab=="buildings" then
    for _,row in ipairs(view.widgets) do if not update_row(view,player,row,game.tick) then return render_rows(view,player,true) end end
  end
  if p.tab=="buildings" then
    local selected=0
    for id in pairs(p.selected) do if owned_building(player,id) then selected=selected+1 else p.selected[id]=nil end end
    view.selection.caption=L("selected",selected)
    view.bulk.visible=p.bulk==true;view.bulk_toggle.toggled=p.bulk==true
    view.rows.style.height=math.max(64,view.rows_height-(p.bulk and 134 or 0))
    for _,e in ipairs(view.bulk_actions) do e.enabled=selected>0 end
    if p.bulk and view.bulk_plan_revision~=view.revision then
      local chosen=view.bulk_plan_ids[view.bulk_plan.selected_index]
      view.bulk_plan_ids,view.bulk_plan.items=plan_items(player)
      view.bulk_plan.selected_index=index_of(view.bulk_plan_ids,chosen)
      view.bulk_plan_revision=view.revision
    end
    view.select_filtered.enabled=#view.ids>0
    local job=binding_job(player.index)
    view.bulk_unbind.enabled=selected>0 and not job
    view.bulk_bind.enabled=view.bulk_unbind.enabled and view.bulk_plan.selected_index>1
    update_details(view,player)
  else
    for _,row in ipairs(view.widgets) do
      row.select.toggled=p.plan_id==row.id
      row.title.style.font_color=p.plan_id==row.id and {1,0.8,0.4} or {0.92,0.92,0.88}
    end
    local f=owned_plan(player,p.plan_id)
    if view.plan_target~=p.plan_id or not view.plan_built
      or f and (view.plan_base~=f.crafting or view.plan_error~=f.validation_error) then
      plan_details(view,player)
      view.plan_target=p.plan_id
      view.plan_built=true
    end
    if f and valid(view.detail_title) then
      view.detail_title.caption=plan_title(f)
      view.detail_counts.caption=L("references",f.count,f.packed_count or 0)
      view.detail_bind_hint.visible=f.count==0
      view.plan_buildings_btn.caption=f.count>0 and L("plan-buildings",f.count) or L("plan-go-bind")
      view.delete.enabled=can_delete(f) and not view.pending_delete
      if view.pending_delete then
        view.delete_question.caption=L("delete-question",f.export.name,f.index,f.revision)
        view.delete_confirm.enabled=can_delete(f)
      end
      view.detail_validation.caption=f.validation_error or "";view.detail_validation.visible=f.validation_error~=nil
    end
    detail_visibility(view,p)
  end
end

local function process_binding_jobs()
  local jobs=storage.management_binding_jobs
  local job=jobs[1]
  local player=game.get_player(job.player_index)
  local can_bind=player and player.force.index==job.force_index
    and (not job.plan_id or owned_plan(player,job.plan_id))
  local last=math.min(job.next_index+bindings_per_tick-1,#job.entries)
  for i=job.next_index,last do
    bind_one(job,job.entries[i],can_bind and player)
  end
  job.next_index=last+1
  if last<#job.entries then return end

  table.remove(jobs,1)
  if #jobs==0 then script.on_nth_tick(1,nil) end
  if job.changed then Factories.refresh_list() end
  if not player then return end
  local caption,tooltip=binding_result(job)
  local view=views()[player.index]
  if view and valid(view.frame) and player.opened==view.frame and view.force_index==player.force.index then
    render_rows(view,player,view.revision~=(storage.management_revision or 0))
    message(view,caption,tooltip)
  else
    player.print(caption)
  end
end

local function sync_binding_timer()
  local jobs=storage.management_binding_jobs
  script.on_nth_tick(1,jobs and #jobs>0 and process_binding_jobs or nil)
end

local function queue_binding(player,view,preferences,plan_id)
  local job=binding_job(player.index)
  if job then message(view,L("bulk-binding-queued",#job.entries));return end

  local entries={}
  for _,id in ipairs(sorted_ids(preferences.selected,function(value) return value==true end)) do
    local b=owned_building(player,id)
    entries[#entries+1]={id=id,factory_index=preferences.plan_filter or (b and b.factory_index),
      multiplier=b and Mode.multiplier(b.operating_parameters),module_revision=b and (b.module_revision or 0)}
  end
  if #entries==0 then return end

  local jobs=storage.management_binding_jobs or {}
  storage.management_binding_jobs=jobs
  jobs[#jobs+1]={player_index=player.index,force_index=player.force.index,plan_id=plan_id,
    selected=preferences.selected,entries=entries,next_index=1,done=0,skipped=0,reasons={},by_key={}}
  if #jobs==1 then sync_binding_timer() end
  message(view,L("bulk-binding-queued",#entries))
end
local function dimensions(player)
  local resolution=player.display_resolution;local scale=player.display_scale
  local width=math.min(1120,math.floor(resolution.width/scale)-40)
  return width,math.max(200,math.floor(resolution.height/scale)-170),width<940
end
function Management.show(player,tab,building_id,plan_id)
  Information.close(player.index);Management.close(player.index)
  local p=preferences(player)
  if tab then p.tab=tab end
  if plan_id then
    p.plan_id=plan_id;p.search="";p.detail_open=true
    local ids=Management.plan_ids(player,p.search)
    p.page=math.floor((index_of(ids,plan_id)-1)/Management.page_size)+1
  end
  if building_id then
    p.binding_id=building_id;p.search="";p.surface=nil;p.status="all";p.plan_filter=nil;p.selected={};p.detail_open=true
    local ids=Management.building_ids(player,p)
    p.page=math.floor((index_of(ids,building_id)-1)/Management.page_size)+1
  end
  local width,height,compact=dimensions(player)
  local frame=player.gui.screen.add{type="frame",name=frame_name,direction="vertical"}
  frame.auto_center=true;frame.style.width=width;frame.style.padding=12
  local view={frame=frame,force_index=player.force.index,samples={},rates={},switching=true,ui_revision=ui_revision,compact=compact}
  storage.management_views=storage.management_views or {};storage.management_views[player.index]=view
  local title=frame.add{type="flow"};title.style.vertical_align="center";title.style.horizontally_stretchable=true
  title.add{type="label",caption=L("title"),style="frame_title",ignored_by_interaction=true}
  local drag=title.add{type="empty-widget",style="draggable_space_header"};drag.style.horizontally_stretchable=true;drag.style.height=24;drag.drag_target=frame
  title.add{type="sprite-button",sprite="utility/close",style="frame_action_button",tooltip=L("close"),tags={action=prefix.."close"}}
  view.tabs=frame.add{type="tabbed-pane",tags={action=prefix.."tabs"}}
  view.tabs.style.width=width-24
  for _,name in ipairs({"buildings","plans"}) do
    local t=view.tabs.add{type="tab",caption=L(name)}
    local content=view.tabs.add{type="flow",direction="vertical"}
    view.tabs.add_tab(t,content)
    if p.tab==name then view.content=content end
  end
  view.tabs.selected_tab_index=p.tab=="plans" and 2 or 1
  view.back=button(view.content,"back-list","back-list");view.back.visible=false
  local column_gap=12
  local body=view.content.add{type="flow"};body.style.horizontal_spacing=column_gap
  local inner=width-48
  view.list_width=compact and inner or math.floor(inner*0.56)
  local detail_pane_width=compact and inner or inner-view.list_width-column_gap
  local detail_padding=12
  -- A visible scrollbar uses 12 px plus 4 px of extra padding on each side.
  view.detail_width=detail_pane_width-2*detail_padding-20
  view.list=body.add{type="flow",direction="vertical"};view.list.style.width=view.list_width;view.list.style.vertical_spacing=6
  local search=view.list.add{type="flow"};search.style.horizontal_spacing=4;search.style.vertical_align="center"
  view.search=search.add{type="textfield",text=p.search,tags={action=prefix.."search-field"},tooltip=L("search-help")}
  view.search.style.width=view.list_width-84
  button(search,"search").style.width=80
  if p.tab=="buildings" then
    local filters=view.list.add{type="flow"};filters.style.horizontal_spacing=8
    view.surface_ids,view.surface=surface_items(player)
    view.surface_revision=storage.management_revision or 0
    view.surface=filters.add{type="drop-down",items=view.surface,selected_index=index_of(view.surface_ids,p.surface),tags={action=prefix.."filter"}}
    view.surface.style.width=math.floor((view.list_width-8)/2)
    local items={};for _,status in ipairs(statuses) do items[#items+1]=L("filter-"..status) end
    view.status=filters.add{type="drop-down",items=items,selected_index=index_of(statuses,p.status),tags={action=prefix.."filter"}}
    view.status.style.width=math.floor((view.list_width-8)/2)
    if p.plan_filter then
      local banner=view.list.add{type="frame",style="inside_shallow_frame_with_padding",direction="horizontal"}
      banner.style.padding=6;banner.style.vertical_align="center";banner.style.width=view.list_width
      local fp=owned_plan(player,p.plan_filter)
      local flabel=banner.add{type="label",caption=L("plan-filter-active",p.plan_filter,fp and fp.export.name or "")}
      flabel.style.font_color=warning;flabel.style.horizontally_stretchable=true;flabel.style.single_line=true
      button(banner,"clear-plan-filter")
    end
  else
    local import_btn=button(view.list,"import")
    import_btn.style="super_factory_management_green";import_btn.style.width=view.list_width
    import_btn.tooltip=L("import-help")
  end
  local tools=view.list.add{type="flow"};tools.style.vertical_align="center";tools.style.horizontal_spacing=6
  view.count=muted_label(tools,"");view.count.style.horizontally_stretchable=true
  if p.tab=="buildings" then view.bulk_toggle=button(tools,"toggle-bulk","bulk-manage") end
  button(tools,"refresh")
  if p.tab=="buildings" then
    local header=view.list.add{type="frame",style="subheader_frame",direction="horizontal"}
    header.style.width=view.list_width;header.style.height=28;header.style.left_padding=8;header.style.right_padding=12
    local h1=label(header,L("building-plan"),view.list_width-20-STATUS_W-RATE_W)
    h1.style.font="default-semibold";h1.style.font_color={0.88,0.88,0.84}
    local h2=label(header,L("status"),STATUS_W)
    h2.style.font="default-semibold";h2.style.font_color={0.88,0.88,0.84}
    local h3=label(header,L("actual-rate"),RATE_W)
    h3.style.font="default-semibold";h3.style.font_color={0.88,0.88,0.84};h3.style.horizontal_align="right"
  end
  view.rows=view.list.add{type="scroll-pane",horizontal_scroll_policy="never",vertical_scroll_policy="auto",style="list_box_scroll_pane"}
  view.rows_height=math.max(100,math.min(540,height-190))
  view.rows.style.width=view.list_width;view.rows.style.height=view.rows_height
  view.pager=view.list.add{type="flow"};view.pager.style.vertical_align="center";view.pager.style.horizontal_spacing=8
  view.previous=button(view.pager,"previous")
  view.page=muted_label(view.pager,"");view.page.style.horizontally_stretchable=true;view.page.style.horizontal_align="center"
  view.next=button(view.pager,"next")
  view.bulk=view.list.add{type="frame",style="inside_shallow_frame_with_padding",direction="vertical",visible=false}
  view.bulk.style.padding=8;view.bulk.style.width=view.list_width
  if p.tab=="buildings" then
    local bulk_inner=view.bulk.add{type="flow",direction="vertical"};bulk_inner.style.vertical_spacing=6
    local bulk_w=view.list_width-16
    local select=bulk_inner.add{type="flow"};select.style.vertical_align="center";select.style.horizontal_spacing=4;select.style.width=bulk_w
    view.selection=heading(select,"");view.selection.style.horizontally_stretchable=true
    button(select,"select-page")
    view.select_filtered=button(select,"select-filtered")
    button(select,"clear-selection")
    local actions,share_bulk=button_row(bulk_inner,bulk_w)
    actions.style.top_margin=0
    local b_pause,b_resume,b_finish=button(actions,"pause"),button(actions,"resume"),button(actions,"finish-stop")
    share_bulk(b_pause,b_resume,b_finish)
    view.bulk_actions={b_pause,b_resume,b_finish}
    local binding=bulk_inner.add{type="flow"};binding.style.horizontal_spacing=4;binding.style.vertical_align="center";binding.style.width=bulk_w
    view.bulk_plan_ids={false}
    view.bulk_plan=binding.add{type="drop-down",items={L("choose-plan")},selected_index=1}
    view.bulk_plan.style.horizontally_stretchable=true;view.bulk_plan.style.minimal_width=140
    view.bulk_bind=button(binding,"bulk-bind");view.bulk_bind.style="super_factory_management_green"
    view.bulk_unbind=button(binding,"bulk-unbind")
  end
  view.detail_container=body.add{type="frame",direction="vertical",style="inside_shallow_frame"}
  view.detail_container.style.padding=0
  local detail_header=view.detail_container.add{type="frame",style="subheader_frame",direction="horizontal"}
  detail_header.style.width=detail_pane_width;detail_header.style.height=36;detail_header.style.left_padding=8;detail_header.style.right_padding=8
  view.detail_heading=detail_header.add{type="label",caption="",style="subheader_caption_label"}
  view.detail_heading.style.maximal_width=detail_pane_width-2*detail_padding;view.detail_heading.style.single_line=true
  view.detail=view.detail_container.add{type="scroll-pane",horizontal_scroll_policy="never",vertical_scroll_policy="auto"}
  view.detail.style.width=detail_pane_width;view.detail.style.height=math.min(674,math.max(164,height-36))
  view.detail.style.padding=detail_padding
  view.message=label(view.content,"",inner);view.message.style.font_color={1,0.8,0.4};view.message.style.top_margin=4
  render_rows(view,player,true)
  player.opened=frame;view.switching=false;sync_timer()
end

function Management.confirm_delete(player,f)
  if f.force_index~=player.force.index or not can_delete(f) then return end
  Management.show(player,"plans",nil,f.index)
  begin_delete_confirmation(views()[player.index],f)
end

function Management.toggle(player)
  if views()[player.index] then Management.close(player.index) else Management.show(player) end
end
function Management.on_gui_closed(event)
  local view=views()[event.player_index]
  if view and not view.switching and event.element==view.frame then Management.close(event.player_index) end
end
local function event_view(event)
  if storage.schema_version~=4 then Management.close(event.player_index);return end
  local view=views()[event.player_index];local player=game.get_player(event.player_index)
  if not view or not player or not valid(event.element) or not contains(view.frame,event.element) then return end
  if player.force.index~=view.force_index then Management.close(player.index);return end
  if view.ui_revision~=ui_revision then Management.show(player);return end
  return view,player,preferences(player)
end
function Management.on_checked(event)
  local view,player,p=event_view(event);if not view then return end
  local id=event.element.tags.id
  if event.element.tags.action==prefix.."select" and owned_building(player,id) then
    p.selected[id]=event.element.state or nil;render_rows(view,player,false)
  end
end
local function apply_search(view,player,p)
  clear_delete_confirmation(view)
  p.search=view.search.text;p.page=1;p.selected={}
  if view.surface then p.surface=view.surface_ids[view.surface.selected_index] or nil;p.status=statuses[view.status.selected_index] end
  render_rows(view,player,true)
end
function Management.on_selection(event)
  local view,player,p=event_view(event)
  if not view then return end
  if event.element.tags.action==prefix.."filter" then apply_search(view,player,p)
  elseif event.element==view.plan then
    local b=owned_building(player,view.target)
    if b then Information.remember_binding(view,b) end
    show_binding_preview(view,player)
  elseif event.element==view.bulk_plan then
    view.bulk_bind.enabled=view.bulk_unbind.enabled and view.bulk_plan.selected_index>1
  end
end
function Management.on_multiplier_changed(event)
  local view,player,p=event_view(event)
  if not view or not view.multiplier_editor then return end
  local b=owned_building(player,p.binding_id)
  if b then Information.multiplier_edited(view.multiplier_editor,event.element,b) end
end
function Management.on_plan_search(event)
  local view,player=event_view(event)
  if view and event.element==view.plan_search then
    sync_detail_plans(view,player,view.plan_ids[view.plan.selected_index])
  end
end
function Management.on_tab_changed(event)
  local view,player,p=event_view(event)
  if not view or event.element~=view.tabs then return end
  p.page=1;p.search="";p.detail_open=false
  Management.show(player,view.tabs.selected_tab_index==2 and "plans" or "buildings")
end
function Management.on_display_changed(event)
  local view=views()[event.player_index];local player=game.get_player(event.player_index)
  if not view or not player then return end
  local draft
  if view.ui_revision==ui_revision and valid(view.plan) then
    draft={target=view.target,binding_snapshot=view.binding_snapshot,multiplier=Information.multiplier_draft(view.multiplier_editor),
      plan=view.plan_ids[view.plan.selected_index],plan_query=view.plan_search.text}
  end
  Management.show(player)
  local next_view=views()[player.index]
  if draft and valid(next_view.plan) and next_view.target==draft.target then
    next_view.binding_snapshot=draft.binding_snapshot
    next_view.plan_search.text=draft.plan_query
    sync_detail_plans(next_view,player,draft.plan)
    local b=owned_building(player,draft.target)
    if b and draft.multiplier and next_view.advanced.visible then
      next_view.advanced.clear()
      next_view.multiplier_editor=Information.create_multiplier_editor(next_view.advanced,next_view.detail_width,b,draft.multiplier)
    end
  end
end
function Management.on_confirmed(event)
  local view,player,p=event_view(event)
  if view and event.element.tags.action==prefix.."search-field" then apply_search(view,player,p) end
end
function Management.on_gui_click(event)
  local view,player,p=event_view(event);if not view then return end
  local action=event.element.tags.action
  if type(action)~="string" then return end
  if view.multiplier_editor and action:sub(1,#(mod_prefix.."multiplier-"))==mod_prefix.."multiplier-" then
    local b=owned_building(player,p.binding_id)
    if b and b.index==view.target and view.advanced.visible and Information.click_multiplier(view.multiplier_editor,event.element,b) then
      render_rows(view,player,false)
    end
    return
  end
  if action:sub(1,#prefix)~=prefix then return end
  action=action:sub(#prefix+1)
  local selected_plan
  if p.tab=="plans" and view.visible_ids[p.plan_id] and view.plan_target==p.plan_id and view.detail_container.visible then
    selected_plan=owned_plan(player,p.plan_id)
  end
  if action=="close" then Management.close(player.index);return
  elseif action=="buildings" or action=="plans" then
    p.page=1;p.search="";Management.show(player,action);return
  elseif action=="import" or action=="new-version" then
    if action=="new-version" and not selected_plan then message(view,L("not-owned"));return end
    local export,reason=FP21.export(player)
    local reconciled
    if export and action=="new-version" then
      export,reason,reconciled=Factoryplanner.prepare_version(player,export,selected_plan)
    elseif export then export,reason=Factoryplanner.prepare_export(player,export) end
    if not export then message(view,reason);return end
    local previous=action=="new-version" and selected_plan.index or nil
    local f=reconciled and selected_plan or Factories.add(export,player.force.index,previous)
    Management.show(player,"plans",nil,f.index)
    if reconciled then message(views()[player.index],L("plan-rechecked")) end
    return
  elseif action=="search" then apply_search(view,player,p);return
  elseif action=="refresh" then render_rows(view,player,true);return
  elseif action=="back-list" then
    clear_delete_confirmation(view);p.detail_open=false;render_rows(view,player,false);return
  elseif action=="toggle-bulk" then
    p.bulk=not p.bulk
    if not p.bulk then p.selected={} end
    render_rows(view,player,true);return
  elseif action=="toggle-binding" then
    p.binding_open=not view.binding_editor.visible
    view.binding_editor.visible=p.binding_open
    local b=owned_building(player,view.target)
    if b and p.binding_open then Information.remember_binding(view,b) end
    show_binding_preview(view,player)
    return
  elseif action=="toggle-advanced" then
    local b=owned_building(player,p.binding_id)
    if not b or b.index~=view.target or not b.factory_index then return end
    p.advanced=not p.advanced;view.advanced.visible=p.advanced
    if p.advanced then
      if not view.multiplier_editor then view.multiplier_editor=Information.create_multiplier_editor(view.advanced,view.detail_width,b) end
      view.detail.scroll_to_element(view.advanced)
    end
  elseif action=="toggle-pause" or action=="finish-one" then
    local b=owned_building(player,p.binding_id)
    if not b then message(view,L("not-owned"));return end
    local done,skipped
    if action=="finish-one" then done,skipped=Management.finish_selected(player,{[b.index]=true})
    else done,skipped=Management.pause_selected(player,{[b.index]=true},not b.paused) end
    if skipped>0 then message(view,L("batch-result",done,skipped)) else message(view,"") end
  elseif action=="previous" or action=="next" then
    clear_delete_confirmation(view)
    p.page=p.page+(action=="next" and 1 or -1);render_rows(view,player,true);return
  elseif action=="clear-plan-filter" then p.plan_filter=nil;p.selected={};Management.show(player);return
  elseif action=="select-page" then
    for _,row in ipairs(view.widgets) do if owned_building(player,row.id) then p.selected[row.id]=true end end
  elseif action=="select-filtered" then
    local ids=Management.building_ids(player,p)
    p.selected={}
    for _,id in ipairs(ids) do p.selected[id]=true end
    render_rows(view,player,true,ids);return
  elseif action=="clear-selection" then p.selected={}
  elseif action=="pause" or action=="resume" then
    local done,skipped=Management.pause_selected(player,p.selected,action=="pause")
    message(view,L("batch-result",done,skipped))
  elseif action=="finish-stop" then
    local done,skipped=Management.finish_selected(player,p.selected)
    message(view,L("batch-result",done,skipped))
  elseif action=="bulk-bind" or action=="bulk-unbind" then
    local plan_id
    if action=="bulk-bind" then
      plan_id=view.bulk_plan_ids[view.bulk_plan.selected_index]
      if not plan_id then message(view,L("choose-plan"));return end
      if not owned_plan(player,plan_id) then message(view,L("not-owned"));return end
    end
    queue_binding(player,view,p,plan_id)
  elseif action=="configure" then
    local id=event.element.tags.id
    local b=view.visible_ids[id] and owned_building(player,id)
    if b then
      p.binding_id=b.index;p.detail_open=true
      message(view,"")
    else message(view,L("not-owned")) end
  elseif action=="locate" then
    local b=owned_building(player,event.element.tags.id)
    if b then
      if not b.is_ghost then Output.ensure_marker(b) end
      Management.close(player.index);player.centered_on=b.entity
    end
    return
  elseif action=="details" then
    local b=owned_building(player,p.binding_id)
    if b and not b.is_ghost then Management.close(player.index);Information.show(player,b) end
    return
  elseif action=="bind" or action=="unbind" then
    local b=owned_building(player,p.binding_id)
    if not b or b.index~=view.target then message(view,L("not-owned"));return end
    if Information.binding_changed(view,b) then
      render_rows(view,player,true);message(view,{"super-factory-panel.binding-stale"});return
    end
    local plan=action=="bind" and view.plan_ids[view.plan.selected_index] or nil
    if action=="bind" and not plan then message(view,L("choose-plan"));return end
    local ok,reason=Management.bind(player,p.binding_id,plan)
    if ok then Information.remember_binding(view,b) end
    message(view,ok and (action=="bind" and L("bound-id",p.binding_id) or L("unbound-id",p.binding_id)) or reason or L("binding-failed"))
  elseif action=="pick-factory" then
    local f=selected_plan
    if not f then message(view,L("not-owned"));return end
    local name,reason=Factoryplanner.pick_factory(player,f)
    if not name then message(view,reason);return end
    Management.close(player.index)
    player.create_local_flying_text{create_at_cursor=true,text={"super-factory.fp-picked",f.export.name,name}}
    return
  elseif action=="plan-details" then
    local id=event.element.tags.id
    if view.visible_ids[id] and owned_plan(player,id) then p.plan_id=id;p.detail_open=true end
  elseif action=="rename" then
    if selected_plan and valid(view.rename) then
      message(view,Factories.rename(selected_plan.index,player.force.index,view.rename.text) and L("renamed") or L("invalid-name"))
    end
  elseif action=="copy" then
    if not selected_plan then return end
    local copy=Factories.copy(selected_plan.index,player.force.index)
    if copy then
      Management.show(player,"plans",nil,copy.index)
      message(views()[player.index],L("copied",copy.index))
    end
    return
  elseif action=="delete" then
    if selected_plan and event.element==view.delete then begin_delete_confirmation(view,selected_plan) end
    return
  elseif action=="delete-cancel" then
    clear_delete_confirmation(view)
  elseif action=="delete-confirm" then
    local target=view.pending_delete
    if not target or event.element~=view.delete_confirm then return end
    clear_delete_confirmation(view)
    local ok=selected_plan and selected_plan.index==target.id and selected_plan.revision==target.revision
      and target.force_index==player.force.index
      and Factories.delete_by_index(target.id,target.force_index,target.revision)
    message(view,ok and L("deleted") or L("delete-help"))
  elseif action=="plan-buildings" then
    local f=selected_plan
    if f then
      p.plan_filter=f.count>0 and p.plan_id or nil
      p.page=1;p.search="";p.surface=nil;p.status="all";p.selected={}
      Management.show(player,"buildings")
    end
    return
  end
  render_rows(view,player,(view.revision~=(storage.management_revision or 0)))
end

function Management.refresh()
  for index,view in pairs(views()) do
    local player=game.get_player(index)
    if not player or player.connected==false or player.force.index~=view.force_index or not valid(view.frame) or player.opened~=view.frame then
      Management.close(index)
    elseif view.ui_revision~=ui_revision then
      Management.show(player)
    else
      local p=preferences(player)
      local rebuild=view.revision~=(storage.management_revision or 0)
      local ids
      -- Native power changes can move a factory between these two filters without a script event.
      local live_power_filter=p.status=="working" or p.status=="blocked"
      if not rebuild and p.tab=="buildings" and p.status~="all"
        and (live_power_filter or view.status_filter~=p.status or view.status_revision~=(storage.management_status_revision or 0)) then
        ids=Management.building_ids(player,p)
        rebuild=not table.compare(ids,view.ids)
        view.status_filter=p.status
        view.status_revision=storage.management_status_revision or 0
      end
      render_rows(view,player,rebuild,ids)
      if p.tab=="plans" and p.plan_id and not owned_plan(player,p.plan_id) then p.plan_id=nil;plan_details(view,player) end
    end
  end
end
function Management.on_load()
  -- The old saved window lacks stage-5 controls. The scheduler upgrades it first.
  if storage.schema_version==4 then sync_timer() else script.on_nth_tick(Management.interval,nil) end
  sync_binding_timer()
end
function Management.initialize()
  for index in pairs(views()) do Management.close(index) end
  storage.management_views={};sync_timer()
  sync_binding_timer()
end
return Management
