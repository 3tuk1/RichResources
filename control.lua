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

local function cancel_all_jobs(rr)
  rr.apply_queue = {}
  rr.apply_total_count = nil
  rr.pending_job = nil
  rr.job_type = nil
  rr.job_multiplier = nil
  rr.manual_chunks = nil
end

local function start_or_restart_sync(rr)
  if rr.job_type == "manual" and rr.apply_queue and #rr.apply_queue > 0 then
    -- 手動コマンド(/drc multiply)実行中は待機枠に入れて完了後に同期する
    rr.pending_job = { type = "sync" }
  else
    -- 既存のsync途中であれば安全に中断して新しい目標倍率で即座に再計算を開始できる
    rr.apply_queue = {}
    rr.apply_total_count = nil
    rr.job_type = "sync"
    rr.job_multiplier = nil
    rr.existing_applied = false
    Worker.start_apply_to_existing_resources()
  end
end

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
          cfg = cfg or Core.get_config("initial")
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
  storage.richResources = storage.richResources or {}
  local rr = storage.richResources
  rr.schema_version = 2
  rr.apply_queue = {}
  rr.multiplier = settings.global["rich-resources-multiplier"].value
  rr.processed_chunks = {}
  rr.delayed_chunks = {}
  rr.existing_applied = false
  rr.reset_count = 1
  rr.manual_seq = 1

  local apply_existing_setting = (settings.global and settings.global["richresources-apply-to-existing-ores"]) and settings.global["richresources-apply-to-existing-ores"].value or false
  if apply_existing_setting then
    rr.job_type = "sync"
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

  local prev_saved_mult = rr.multiplier
  local new_setting_mult = settings.global["rich-resources-multiplier"].value
  rr.multiplier = new_setting_mult

  -- 旧キャッシュ削除
  if rr.processed_entities then
    rr.processed_entities = nil
  end
  if not rr.apply_queue then rr.apply_queue = {} end
  if not rr.processed_chunks then rr.processed_chunks = {} end
  if not rr.delayed_chunks then rr.delayed_chunks = {} end
  if not rr.reset_count then rr.reset_count = rr.generation or 1 end
  if not rr.manual_seq then rr.manual_seq = 1 end

  -- 旧世代番号ベース(schema < 2)からチャンク別適用倍率記録(schema 2)への自動マイグレーション
  if not rr.schema_version or rr.schema_version < 2 then
    local migrated_mult = prev_saved_mult or new_setting_mult or 1
    local min_valid_gen = rr.base_generation or 1
    for _, s_chunks in pairs(rr.processed_chunks) do
      for cid, val in pairs(s_chunks) do
        if type(val) == "number" and val >= min_valid_gen then
          s_chunks[cid] = migrated_mult
        else
          s_chunks[cid] = nil
        end
      end
    end
    rr.schema_version = 2
    rr.generation = nil
    rr.base_generation = nil
  end

  local apply_existing_setting = (settings.global and settings.global["richresources-apply-to-existing-ores"]) and settings.global["richresources-apply-to-existing-ores"].value or false
  local mult_changed = (prev_saved_mult ~= nil and math.abs(prev_saved_mult - new_setting_mult) > 1e-9)
  if apply_existing_setting and (not rr.existing_applied or mult_changed) and #rr.apply_queue == 0 then
    rr.job_type = "sync"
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

    -- 「生成済みの資源にも適用する」がオンなら、既存の処理済み資源も差分倍率で自動再調整する
    if settings.global["richresources-apply-to-existing-ores"].value then
      start_or_restart_sync(rr)
    end

  elseif event.setting == "richresources-apply-to-existing-ores" then
    if settings.global["richresources-apply-to-existing-ores"].value then
      start_or_restart_sync(rr)
    else
      cancel_all_jobs(rr)
      game.print({"message.rich-resources-stops-applying"})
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

-- チャットコマンド: /drc (/DRC も対応) [help|status|apply|multiply <倍率>|reset|stop]
local function handle_drc_command(cmd)
  local player = cmd.player_index and game.get_player(cmd.player_index) or nil
  local function reply(msg)
    if player then
      player.print(msg)
    else
      game.print(msg)
    end
  end

  local rr = storage and storage.richResources
  if not rr then
    reply({"message.rich-resources-debug-status-uninitialized"})
    return
  end

  local raw = (cmd.parameter or ""):match("^%s*(.-)%s*$")
  local sub, arg = raw:match("^(%S+)%s*(.-)$")
  sub = sub and sub:lower() or "help"

  if sub == "help" then
    reply({"message.rich-resources-cmd-help-header"})
    reply({"message.rich-resources-cmd-help-status"})
    reply({"message.rich-resources-cmd-help-apply"})
    reply({"message.rich-resources-cmd-help-multiply"})
    reply({"message.rich-resources-cmd-help-reset"})
    reply({"message.rich-resources-cmd-help-stop"})
    return
  end

  if sub == "status" then
    local chunk_count = 0
    if rr.processed_chunks then
      for _, s_chunks in pairs(rr.processed_chunks) do
        for _ in pairs(s_chunks) do
          chunk_count = chunk_count + 1
        end
      end
    end
    local auto_on = settings.global["richresources-apply-to-existing-ores"].value
    local auto_label = auto_on and {"message.rich-resources-bool-true"} or {"message.rich-resources-bool-false"}
    local queue_len = rr.apply_queue and #rr.apply_queue or 0
    reply({"message.rich-resources-cmd-status-line", tostring(rr.multiplier), auto_label, chunk_count, queue_len})
    return
  end

  -- 状態を変更するサブコマンドはマルチプレイでは管理者のみ許可
  if player and not player.admin then
    reply({"message.rich-resources-cmd-admin-only"})
    return
  end

  if sub == "apply" then
    start_or_restart_sync(rr)
    sync_tick_handler()

  elseif sub == "multiply" or sub == "mul" then
    local factor = tonumber(arg)
    if not factor or factor < 0.001 or factor > 1000000 then
      reply({"message.rich-resources-cmd-invalid-factor"})
      return
    end

    game.print({"message.rich-resources-queueing-maintenance", factor})
    local job_params = {
      type = "manual",
      multiplier = factor
    }
    if rr.apply_queue and #rr.apply_queue > 0 then
      rr.pending_job = job_params
    else
      rr.manual_seq = (rr.manual_seq or 1) + 1
      rr.manual_chunks = {}
      rr.job_type = "manual"
      rr.job_multiplier = factor
      Worker.start_apply_to_existing_resources()
    end
    sync_tick_handler()

  elseif sub == "reset" then
    cancel_all_jobs(rr)
    rr.reset_count = (rr.reset_count or 1) + 1
    rr.processed_chunks = {}
    rr.existing_applied = false
    game.print({"message.rich-resources-processed-chunks-reset"})
    sync_tick_handler()

  elseif sub == "stop" then
    cancel_all_jobs(rr)
    game.print({"message.rich-resources-stops-applying"})
    sync_tick_handler()

  else
    reply({"message.rich-resources-cmd-unknown", sub})
  end
end

-- Factorio のコマンド名は大文字・小文字を区別するため、/drc・/DRC に加え、他MOD競合時の予備として /dynamic-resource-control も登録
for _, cmd_name in ipairs({"drc", "DRC", "dynamic-resource-control"}) do
  if not commands.commands[cmd_name] and not commands.game_commands[cmd_name] then
    commands.add_command(cmd_name, {"message.rich-resources-cmd-description"}, handle_drc_command)
  end
end
