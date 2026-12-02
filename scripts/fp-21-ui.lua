local FP21 = require("scripts.fp-21")
local Mining = require("scripts.mining")
local Plan = require("scripts.plan")
local UI = {}
local interval = 2 -- temporary deferred work; never poll while idle

local function find(root, predicate)
  if not root or not root.valid then return nil end
  if predicate(root) then return root end
  for _, child in ipairs(root.children or {}) do
    local result = find(child, predicate)
    if result then return result end
  end
end

local function production_table(root)
  return find(root, function(element)
    return element.type == "table" and element.style.name == "fp_table_production"
      and element.get_mod() == "factoryplanner"
  end)
end

local function observe_production(player)
  local data = storage.playerdata[player.index]
  if not data then return end
  local id, root = FP21.current_factory_id(player)
  local element = id and production_table(root)
  data.fp21_production = element and {factory_id=id, force_index=player.force.index, root=root, element=element}
end

local function mining_context(player, export)
  for _, line in ipairs(export.lines) do
    if line.mining_resource and Mining.uses_productivity(prototypes.entity[line.name]) then
      local custom = export.fp_factory_pack.productivity_boni
      return custom and custom["custom-mining"] or Mining.bonus(player.force)
    end
  end
end

local function productivity_revisions(force_index, context)
  local all = storage.fp21_productivity_revisions
  local revisions = all and all[force_index]
  local result = {reset=revisions and revisions.reset or 0}
  for recipe in pairs(context) do
    result[recipe] = revisions and revisions.recipes[recipe] or 0
  end
  return result
end

function UI.research_changed(force_index, effects)
  storage.fp21_productivity_revisions = storage.fp21_productivity_revisions or {}
  local all = storage.fp21_productivity_revisions
  local revisions = all[force_index]
  if not effects then
    all[force_index] = {reset=(revisions and revisions.reset or 0) + 1, recipes={}}
    return
  end
  for _, effect in ipairs(effects) do
    if effect.type == "change-recipe-productivity" and effect.change ~= 0 then
      revisions = revisions or {reset=0, recipes={}}
      local recipe = effect.recipe
      revisions.recipes[recipe] = (revisions.recipes[recipe] or 0) + 1
    end
  end
  all[force_index] = revisions
end

function UI.export_is_current(player, export)
  local context = Plan.productivity_context(export.lines, player.force)
  if not next(context) then return true end
  local data = storage.playerdata[player.index]
  local proof = data and data.fp21_proofs and data.fp21_proofs[export.fp_factory_id]
  if proof and proof.force_index == player.force.index and proof.location == export.space_location
    and proof.emissions == export.calculate_emissions and proof.pack == export.fp_factory_export_string
    and proof.mining_bonus == mining_context(player, export)
    and table.compare(proof.productivity, context)
    and proof.revisions and table.compare(proof.revisions, productivity_revisions(player.force.index, context)) then
    return true, Plan.productivity_revision
  end
  observe_production(player)
  return false
end

-- FP handles the event first. On the production page the native refresh solves
-- synchronously, then clears and rebuilds this table. Debounced events do neither.
-- Keep the GUI witness in addition to accounting for FP's click/key debounce:
-- viewing another page, a click by itself, and elapsed ticks cannot certify a solve.
function UI.observe_refresh(event)
  local version = script.active_mods.factoryplanner
  if version ~= "2.1.21" and version ~= "2.1.22" then return end
  local player = game.get_player(event.player_index)
  local data = player and storage.playerdata[player.index]
  if not data then return end
  local action = event.input_name or "refresh_production"
  local last = data.fp21_refresh_attempts or {}
  data.fp21_refresh_attempts = last
  local previous = last[action]
  last[action] = not game.tick_paused and event.tick or nil

  local before = data.fp21_production
  observe_production(player)
  local after = data.fp21_production
  if not after or not before or before.element.valid or not before.root.valid
    or before.root ~= after.root or before.factory_id ~= after.factory_id or before.force_index ~= after.force_index
    or (previous and not game.tick_paused and event.tick - previous < 20) then return end

  local export = FP21.export(player)
  if not export or export.fp_factory_id ~= after.factory_id then return end
  local context = Plan.productivity_context(export.lines, player.force)
  if next(context) then
    data.fp21_proofs = data.fp21_proofs or {}
    data.fp21_proofs[after.factory_id] = {
      force_index=player.force.index, location=export.space_location, emissions=export.calculate_emissions,
      pack=export.fp_factory_export_string, productivity=context, mining_bonus=mining_context(player, export),
      revisions=productivity_revisions(player.force.index, context),
    }
  end
  return player, after.factory_id
end

function UI.clear_freshness(data)
  if not data then return end
  data.fp21_production, data.fp21_proofs = nil, nil
end

function UI.clear_force_revision(force_index)
  if storage.fp21_productivity_revisions then storage.fp21_productivity_revisions[force_index] = nil end
end

local function source(player)
  local factory = Factories.held_by(player.index)
  local export = factory and factory.export
  if not export then return nil end
  if export.fp_factory_export_string then return export.fp_factory_export_string end
  if export.fp_factory_pack_schema == 2 and export.fp_factory_pack then
    return helpers.encode_string(helpers.table_to_json({factories={export.fp_factory_pack},
      export_modset=export.fp_factory_modset or {factoryplanner=export.fp_factory_pack_version}}))
  end
end

function UI.on_gui_opened(event)
  if not FP21.enabled() then return end
  local player = game.get_player(event.player_index)
  if not player then return end
  observe_production(player)
  local main = find(player.gui.screen, function(e)
    return e.name == "fp_frame_main_dialog" or e.name == "factoryplanner_mainframe"
  end)
  local native_import = find(main, function(e)
    local tags=e.tags or {}
    return tags.mod=="fp" and tags.on_gui_click=="factory_list_open_dialog" and tags.type=="import"
  end)
  if not native_import then return end
  local row=native_import.parent
  if not row[mod_prefix .. "summon-super-factory"] then
    row.add{type="sprite-button", name=mod_prefix .. "summon-super-factory", style="tool_button",
      sprite="entity/" .. mod_prefix .. "container-1", tooltip={"super-factory.fp-confirm-tip"},
      mouse_button_filter={"left","middle","right"}}
  end
  local back=row[mod_prefix .. "fp-return"]
  if not back then
    back=row.add{type="sprite-button", name=mod_prefix .. "fp-return", style="tool_button",
      sprite="utility/import", tooltip={"super-factory.fp-return"},
      tags={mod="fp", on_gui_click="factory_list_open_dialog", type="import"}}
  end
  back.enabled=source(player) ~= nil
end

local function sync_timer()
  local pending=false
  for _, pd in pairs(storage.playerdata or {}) do if pd.fp21_pending then pending=true;break end end
  script.on_nth_tick(interval,pending and UI.process_pending or nil)
end

local function selection(player)
  local selected=find(player.gui.screen,function(e)
    local tags=e.tags or {}
    return tags.mod=="fp" and tags.on_gui_click=="act_on_factory" and e.toggled
  end)
  local location=FP21.get_location(player.gui.screen)
  return tostring(selected and selected.tags.factory_id) .. "/" .. tostring(location and location.name)
end

function UI.queue(event, kind)
  if not FP21.enabled() then return end
  local pd=storage.playerdata[event.player_index]
  if not pd then return end
  if kind=="refresh" and pd.fp21_pending then return end
  pd.fp21_pending={kind=kind,button=event.button,shift=event.shift}
  if kind=="export" then pd.fp21_pending.selection=selection(game.get_player(event.player_index)) end
  -- FP can pause the single-player simulation while its interface is open.
  -- Its GUI handler runs before ours (required dependency), so process here
  -- when waiting for a simulation tick would otherwise never complete.
  if game.tick_paused then UI.process_pending() else sync_timer() end
end

function UI.observe(event) UI.queue(event,"refresh") end

function UI.process_pending()
  for index, pd in pairs(storage.playerdata) do
    local pending=pd.fp21_pending
    if pending then
      pd.fp21_pending=nil
      local player=game.get_player(index)
      if player and player.valid then
        if pending.kind=="export" then
          if pending.selection==selection(player) then
            Factoryplanner.on_gui_click{player_index=index,button=pending.button,shift=pending.shift}
          else
            player.create_local_flying_text{create_at_cursor=true,text={"super-factory.fp21-selection-changed"}}
          end
        elseif pending.kind=="return" then
          local text=source(player)
          local field=find(player.gui.screen,function(e) return (e.tags or {}).on_gui_text_changed=="import_string" end)
          local button=find(player.gui.screen,function(e) return (e.tags or {}).on_gui_click=="import_factories" end)
          if text and field and button then
            field.text=text;button.enabled=true;field.focus();field.select_all()
          else
            player.create_local_flying_text{create_at_cursor=true,text={"super-factory.fp-no-source"}}
          end
        end
        UI.on_gui_opened{player_index=index}
      end
    end
  end
  sync_timer()
end

function UI.on_load() sync_timer() end
return UI
