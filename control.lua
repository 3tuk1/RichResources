local Core = require("scripts.core")
local Processor = require("scripts.processor")
local Worker = require("scripts.worker")
local Debug = require("scripts.debug")

Debug.register()

local on_tick_handler

local function has_active_work()
  local rr = storage and storage.richResources
  if not rr then return false end
  local has_delayed = rr.delayed_chunks and #rr.delayed_chunks > 0
  local has_apply = rr.apply_queue and #rr.apply_queue > 0
  return (has_delayed or has_apply) and true or false
end

local function sync_tick_handler()
  if has_active_work() then
    script.on_event(defines.events.on_tick, on_tick_handler)
  else
    script.on_event(defines.events.on_tick, nil)
  end
end

Worker.set_on_queue_changed(sync_tick_handler)

on_tick_handler = function(event)
  local rr = storage and storage.richResources
  if not rr then
    script.on_event(defines.events.on_tick, nil)
    return
  end

  local delayed = rr.delayed_chunks
  if delayed and #delayed > 0 then
    local cfg = nil
    for i = #delayed, 1, -1 do
      local item = delayed[i]
      if item.tick < event.tick then
        local surface = game.surfaces[item.surface_index]
        if surface and surface.valid then
          cfg = cfg or Core.get_config(false)
          Processor.apply_rich_resources_in_area(surface, item.area, nil, cfg)
        end
        table.remove(delayed, i)
      end
    end
  end

  Worker.process_apply_queue(event)
  sync_tick_handler()
end

script.on_init(function()
  -- storage is provided by the game engine in 2.0
  storage.richResources = storage.richResources or {}
  storage.richResources.apply_queue = {}
  storage.richResources.multiplier = settings.global["rich-resources-multiplier"].value
  storage.richResources.processed_chunks = {}
  storage.richResources.delayed_chunks = {}
  storage.richResources.existing_applied = false
  storage.richResources.generation = 1
  storage.richResources.base_generation = 1

  -- 既存リソースへの適用を開始
  local apply_existing_setting = (settings.global and settings.global["richresources-apply-to-existing-ores"]) and settings.global["richresources-apply-to-existing-ores"].value or false
  if apply_existing_setting then
    Worker.start_apply_to_existing_resources()
  end

  sync_tick_handler()
end)

script.on_load(function()
  -- Hostと完全一致する条件（storage内のキュー有無）でon_tickを復元し、Desync防止とアイドル負荷0を両立
  if has_active_work() then
    script.on_event(defines.events.on_tick, on_tick_handler)
  end
end)

script.on_configuration_changed(function()
  if not storage.richResources then storage.richResources = {} end
  local rr = storage.richResources

  rr.multiplier = settings.global["rich-resources-multiplier"].value

  -- セーブデータ肥大化の原因だった旧キャッシュを完全に削除
  if rr.processed_entities then
    rr.processed_entities = nil
  end
  if not rr.apply_queue then rr.apply_queue = {} end
  if not rr.processed_chunks then rr.processed_chunks = {} end
  if not rr.delayed_chunks then rr.delayed_chunks = {} end
  if not rr.generation then rr.generation = 1 end
  if not rr.base_generation then rr.base_generation = 1 end

  local apply_existing_setting = (settings.global and settings.global["richresources-apply-to-existing-ores"]) and settings.global["richresources-apply-to-existing-ores"].value or false
  -- on_init 直後に on_configuration_changed が続けて呼ばれた場合の二重開始メッセージを抑止
  if apply_existing_setting and not rr.existing_applied and #rr.apply_queue == 0 then
    pcall(function() Worker.start_apply_to_existing_resources() end)
  end

  sync_tick_handler()
end)

script.on_event(defines.events.on_runtime_mod_setting_changed, function(event)
  local rr = storage and storage.richResources
  if not rr then return end

  if event.setting == "rich-resources-multiplier" then
    rr.multiplier = settings.global["rich-resources-multiplier"].value
    game.print({"message.rich-resources-multiplier-updated", rr.multiplier})

  elseif event.setting == "richresources-apply-to-existing-ores" then
    if settings.global["richresources-apply-to-existing-ores"].value then
      Worker.start_apply_to_existing_resources()
    else
      -- 停止時はキューをクリアする
      rr.apply_queue = {}
      rr.apply_total_count = nil
      rr.pending_job = nil
      rr.job_type = nil
      rr.job_multiplier = nil
      game.print({"message.rich-resources-stops-applying"})
    end

  elseif event.setting == "richresources-reset-processed-list" then
    -- 実行中の処理（追加倍率を含む）や予約ジョブを中止してからリセットする
    rr.apply_queue = {}
    rr.apply_total_count = nil
    rr.pending_job = nil
    rr.job_type = nil
    rr.job_multiplier = nil

    rr.generation = (rr.generation or 1) + 1
    rr.base_generation = rr.generation
    rr.processed_chunks = {}
    rr.existing_applied = false
    game.print({"message.rich-resources-processed-chunks-reset"})
    if settings.global["richresources-apply-to-existing-ores"].value then
      Worker.start_apply_to_existing_resources()
    end

  elseif event.setting == "richresources-apply-maintenance" then
    local maint_mult = settings.global["rich-resources-maintenance-multiplier"].value
    game.print({"message.rich-resources-queueing-maintenance", maint_mult})

    local job_params = {
      type = "maintenance",
      multiplier = maint_mult
    }

    if rr.apply_queue and #rr.apply_queue > 0 then
      rr.pending_job = job_params
    else
      rr.generation = (rr.generation or 1) + 1
      rr.job_type = job_params.type
      rr.job_multiplier = job_params.multiplier
      Worker.start_apply_to_existing_resources()
    end
  end

  sync_tick_handler()
end)

script.on_event(defines.events.on_chunk_generated, function(event)
  local rr = storage and storage.richResources
  if not rr then return end
  local multiplier = rr.multiplier
  if not Core.has_active_effect(multiplier, nil, false) then return end

  if not rr.delayed_chunks then rr.delayed_chunks = {} end

  local safe_area = {
    left_top = {x = event.area.left_top.x, y = event.area.left_top.y},
    right_bottom = {x = event.area.right_bottom.x, y = event.area.right_bottom.y}
  }
  table.insert(rr.delayed_chunks, {
    surface_index = event.surface.index,
    area = safe_area,
    tick = event.tick
  })

  sync_tick_handler()
end)

-- Space Exploration の Trim Surface や Space Age のプラットフォーム削除に対応
script.on_event(defines.events.on_chunk_deleted, function(event)
  local rr = storage and storage.richResources
  local surface_chunks = rr and rr.processed_chunks and rr.processed_chunks[event.surface_index]
  if not surface_chunks or not event.positions then return end

  for i = 1, #event.positions do
    local pos = event.positions[i]
    surface_chunks[pos.x .. "_" .. pos.y] = nil
  end
end)

local function clear_surface_cache(event)
  local rr = storage and storage.richResources
  if rr and rr.processed_chunks then
    rr.processed_chunks[event.surface_index] = nil
  end
end

script.on_event(defines.events.on_surface_deleted, clear_surface_cache)
script.on_event(defines.events.on_surface_cleared, clear_surface_cache)
