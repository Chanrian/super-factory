local Requests={}

local function owned_record(id)
  return storage.logistic_requests and storage.logistic_requests[id]
end

function Requests.forget(id)
  local record=owned_record(id)
  if not record then return end
  storage.logistic_requests[id]=nil
  storage.deathrattles[record.registration]=nil
end

local function protected_section(record,entity)
  local section=record and record.section
  if section and section.valid and section.owner==entity and section.is_manual and section.group==""
    and section.active==record.active and section.multiplier==record.multiplier
    and table.compare(section.filters,record.filters) then
    return section
  end
end

local function has_duplicate(sections,filters)
  local requested={}
  for _,filter in ipairs(filters) do
    local value=filter.value
    requested[value.name]=requested[value.name] or {}
    requested[value.name][value.quality]=true
  end
  for _,section in ipairs(sections.sections) do
    if section.active and section.multiplier>0 then
      for _,filter in pairs(section.filters) do
        local value=filter.value
        local qualities=value and value.type=="item" and requested[value.name]
        if qualities and qualities[value.quality or "normal"] and (filter.min or 0)>0 then return true end
      end
    end
  end
  return false
end

function Requests.apply(entity,filters,player)
  local id=entity.unit_number
  local sections=entity.get_logistic_sections()
  if not id or not sections then return end
  local record=owned_record(id)
  local section=protected_section(record,entity)
  if not section then
    Requests.forget(id)
    if #filters==0 then return end
    local duplicate=player and has_duplicate(sections,filters)
    section=sections.add_section()
    if not section then
      if player then player.print({"super-factory-lifecycle.logistics-no-section"}) end
      return
    end
    local registration=script.register_on_object_destroyed(section)
    record={section=section,registration=registration,active=section.active,multiplier=section.multiplier}
    storage.logistic_requests=storage.logistic_requests or {}
    storage.logistic_requests[id]=record
    storage.deathrattles[registration]={name="logistic-requests",entity_id=id}
    if duplicate then player.print({"super-factory-lifecycle.logistics-duplicate"}) end
  end
  section.filters=filters
  record.filters=section.filters
end

-- A player changing a slot takes over the section, even if they later restore its previous value.
script.on_event(defines.events.on_entity_logistic_slot_changed,function(event)
  if not event.player_index or not event.entity.valid then return end
  local id=event.entity.unit_number
  local record=owned_record(id)
  if record and record.section==event.section then Requests.forget(id) end
end)

script.on_event(defines.events.on_blueprint_settings_pasted,function(event)
  if event.entity.valid then Requests.forget(event.entity.unit_number) end
end)

return Requests
