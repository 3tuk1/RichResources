local Core = require("scripts.core")
local Worker = {}

local CHUNK_SIZE = 32
local on_queue_changed_cb = nil

function Worker.set_on_queue_changed(cb)
  on_queue_changed_cb = cb
end

local function notify_queue_changed()
  if on_queue_changed_cb then
    on_queue_changed_cb()
  end
end

local function get_job_type_locale(job_type)
  if job_type == "manual" then
    return {"message.rich-resources-job-type-manual"}
  elseif job_type == "sync" then
    return {"message.rich-resources-job-type-sync"}
  end
  return {"message.rich-resources-job-type-unknown"}
end

local function start_pending_job()
  local rr = storage.richResources
  local next_job = rr and rr.pending_job
  if not next_job then return false end

  rr.pending_job = nil
  rr.job_type = next_job.type or "sync"
  rr.job_multiplier = next_job.multiplier
  if rr.job_type == "manual" then
    rr.manual_seq = (rr.manual_seq or 1) + 1
    rr.manual_chunks = {}
  else
    rr.existing_applied = false
  end

  local disp_mult = (rr.job_type == "manual") and (rr.job_multiplier or 1) or (rr.multiplier or 1)
  game.print({"message.rich-resources-started-queued-task", get_job_type_locale(rr.job_type), disp_mult})
  Worker.start_apply_to_existing_resources()
  return true
end

function Worker.process_apply_queue(event)
  local rr = storage and storage.richResources
  if not rr or not rr.apply_queue then
    return
  end

  local queue = rr.apply_queue
  if #queue == 0 then return end

  local is_manual = (rr.job_type == "manual")
  local target_mult = rr.multiplier or 1
  local manual_mult = rr.job_multiplier or 1

  local cfg_initial, cfg_delta, cfg_manual
  local initial_has_effect = false

  if is_manual then
    cfg_manual = Core.get_config("manual")
    rr.manual_chunks = rr.manual_chunks or {}
  else
    cfg_initial = Core.get_config("initial")
    cfg_delta = Core.get_config("delta")
    initial_has_effect = Core.has_active_effect(target_mult, cfg_initial, true)
  end

  rr.processed_chunks = rr.processed_chunks or {}

  -- 設定から1ティックあたりの最大処理数を取得
  local max_tasks = (settings.global["richresources-tasks-per-tick"] and settings.global["richresources-tasks-per-tick"].value) or 50

  -- 開始時の総チャンク数を基準に一定速度で処理し、約10秒(600ティック)で完了させる
  local target_ticks = 600
  local total_chunks = rr.apply_total_count or #queue
  local calculated_tasks = math.ceil(total_chunks / target_ticks)
  local lower_limit = math.min(5, max_tasks)
  local tasks_per_tick = math.max(lower_limit, math.min(max_tasks, calculated_tasks))
  local to_process = math.min(tasks_per_tick, #queue)

  local reset_salt = rr.reset_count or 1
  local manual_salt = rr.manual_seq or 2

  for _ = 1, to_process do
    local job = table.remove(queue)
    if job then
      local surface = game.get_surface(job.surface_index)
      -- 未生成チャンクを処理済みにマークしないよう is_chunk_generated を必ず確認する
      if surface and surface.valid and surface.is_chunk_generated({job.x, job.y}) then
        local surface_idx = surface.index
        local surface_chunks = rr.processed_chunks[surface_idx]
        if not surface_chunks then
          surface_chunks = {}
          rr.processed_chunks[surface_idx] = surface_chunks
        end

        local chunk_id = job.x .. "_" .. job.y
        local apply_mult = nil
        local active_cfg = nil
        local rng_salt = reset_salt
        local record_target_mult = nil

        if is_manual then
          local m_surface = rr.manual_chunks[surface_idx]
          if not m_surface then
            m_surface = {}
            rr.manual_chunks[surface_idx] = m_surface
          end
          if not m_surface[chunk_id] then
            m_surface[chunk_id] = true
            apply_mult = manual_mult
            active_cfg = cfg_manual
            rng_salt = manual_salt
          end
        else
          local prev_mult = surface_chunks[chunk_id]
          if prev_mult == nil then
            -- 未処理チャンク：基本倍率＋距離ボーナス＋ゆらぎを初回適用
            if initial_has_effect then
              apply_mult = target_mult
              active_cfg = cfg_initial
              record_target_mult = target_mult
            end
          elseif type(prev_mult) == "number" and prev_mult > 0 then
            -- 処理済みチャンク：前回倍率と現在倍率に差がある場合のみ差分比 (target / prev) を適用
            if math.abs(prev_mult - target_mult) > 1e-9 then
              apply_mult = target_mult / prev_mult
              active_cfg = cfg_delta
              record_target_mult = target_mult
            end
          end
        end

        if apply_mult and active_cfg then
          local left_x = job.x * CHUNK_SIZE
          local top_y = job.y * CHUNK_SIZE
          local right_x = left_x + CHUNK_SIZE
          local bottom_y = top_y + CHUNK_SIZE
          local area = {
            left_top = {x = left_x, y = top_y},
            right_bottom = {x = right_x, y = bottom_y}
          }

          local entities = surface.find_entities_filtered{area = area, type = "resource"}
          local entity_count = #entities

          if entity_count > 0 then
            local rng = (active_cfg.randomness > 0) and Core.create_chunk_rng(surface, job.x, job.y, rng_salt) or nil
            local processed_delta = 0

            for j = 1, entity_count do
              local entity = entities[j]
              local pos = entity.position
              if pos.x >= left_x and pos.x < right_x and
                 pos.y >= top_y and pos.y < bottom_y then
                if Core.apply_multiplier(entity, apply_mult, rng, active_cfg) then
                  processed_delta = processed_delta + 1
                end
              end
            end

            if processed_delta > 0 then
              rr.apply_processed_count = (rr.apply_processed_count or 0) + processed_delta
            end
          end

          if record_target_mult ~= nil then
            surface_chunks[chunk_id] = record_target_mult
          end
        end
      end
    end
  end

  if #queue == 0 then
    rr.apply_queue = {}
    rr.apply_total_count = nil
    rr.manual_chunks = nil

    if not is_manual then
      rr.existing_applied = true
    end

    rr.job_type = nil
    rr.job_multiplier = nil

    game.print({"message.rich-resources-finished-applying"})

    start_pending_job()
    notify_queue_changed()
  end
end

function Worker.start_apply_to_existing_resources()
  local rr = storage and storage.richResources
  if not rr then return false end

  if rr.apply_queue and #rr.apply_queue > 0 then
    game.print({"message.rich-resources-job-already-running"})
    return false
  end

  local queue = {}
  local count = 0

  -- 生成済みチャンクのみを列挙してキューに入れる（未生成チャンクの誤スキップ防止）
  for _, surface in pairs(game.surfaces) do
    if surface.valid then
      local s_idx = surface.index
      for chunk in surface.get_chunks() do
        if surface.is_chunk_generated({chunk.x, chunk.y}) then
          count = count + 1
          queue[count] = {
            surface_index = s_idx,
            x = chunk.x,
            y = chunk.y
          }
        end
      end
    end
  end

  rr.apply_queue = queue
  rr.apply_total_count = count
  rr.apply_processed_count = 0

  game.print({"message.rich-resources-recalculation-started", count})

  if count == 0 then
    rr.apply_total_count = nil
    rr.manual_chunks = nil
    if rr.job_type ~= "manual" then
      rr.existing_applied = true
    end
    rr.job_type = nil
    rr.job_multiplier = nil
    start_pending_job()
  end

  notify_queue_changed()
  return true
end

return Worker
