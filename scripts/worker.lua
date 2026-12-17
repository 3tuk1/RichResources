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
  if job_type == "maintenance" then
    return {"message.rich-resources-job-type-maintenance"}
  end
  return {"message.rich-resources-job-type-unknown"}
end

local function start_pending_job()
  local rr = storage.richResources
  local next_job = rr and rr.pending_job
  if not next_job then return false end

  rr.pending_job = nil
  rr.generation = (rr.generation or 1) + 1
  rr.job_type = next_job.type
  rr.job_multiplier = next_job.multiplier
  if next_job.type ~= "maintenance" then
    rr.existing_applied = false
  end
  game.print({"message.rich-resources-started-queued-task", get_job_type_locale(next_job.type), (next_job.multiplier or 1)})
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

  local is_maintenance = (rr.job_type == "maintenance")
  local cfg = Core.get_config(is_maintenance)
  local multiplier = rr.multiplier or 1

  if is_maintenance then
    multiplier = rr.job_multiplier or 1
  else
    if not rr.job_type and not Core.has_active_effect(multiplier, cfg, true) then
      -- 有効な変更要素がない場合はキューをクリアして待機ジョブへ進む
      rr.apply_queue = {}
      rr.existing_applied = true
      start_pending_job()
      notify_queue_changed()
      return
    end
  end

  local current_gen = rr.generation or 1
  local base_gen = rr.base_generation or 1
  rr.processed_chunks = rr.processed_chunks or {}

  -- 設定から1ティックあたりの最大処理数を取得
  local max_tasks = (settings.global["richresources-tasks-per-tick"] and settings.global["richresources-tasks-per-tick"].value) or 50

  -- 動的スケーリング：開始時の総チャンク数を基準に一定速度で処理し、約10秒(600ティック)で完了させる
  local target_ticks = 600
  local total_chunks = rr.apply_total_count or #queue
  local calculated_tasks = math.ceil(total_chunks / target_ticks)
  local lower_limit = math.min(5, max_tasks)
  local tasks_per_tick = math.max(lower_limit, math.min(max_tasks, calculated_tasks))
  local to_process = math.min(tasks_per_tick, #queue)

  local need_rng = cfg.randomness > 0
  local rng_gen = is_maintenance and current_gen or base_gen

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
        local chunk_gen = surface_chunks[chunk_id] or 0

        local should_process = false
        if is_maintenance then
          -- 現在のリセット世代で処理済み、かつ今回の追加倍率世代より古いチャンクのみ追加適用
          if chunk_gen >= base_gen and chunk_gen < current_gen then
            should_process = true
          end
        else
          -- 現在のリセット世代で未処理のチャンクのみ適用（追加倍率の途中中止後にオンへ戻しても二重適用されない）
          if chunk_gen < base_gen then
            should_process = true
          end
        end

        if should_process then
          local left_x = job.x * CHUNK_SIZE
          local top_y = job.y * CHUNK_SIZE
          local right_x = left_x + CHUNK_SIZE
          local bottom_y = top_y + CHUNK_SIZE
          local area = {
            left_top = {x = left_x, y = top_y},
            right_bottom = {x = right_x, y = bottom_y}
          }

          -- 最適化: 資源が存在し、かつランダム変動が有効な場合のみRNGを生成する
          local entities = surface.find_entities_filtered{area = area, type = "resource"}
          local entity_count = #entities

          if entity_count > 0 then
            local rng = need_rng and Core.create_chunk_rng(surface, job.x, job.y, rng_gen) or nil
            local processed_delta = 0

            for j = 1, entity_count do
              local entity = entities[j]
              local pos = entity.position
              if pos.x >= left_x and pos.x < right_x and
                 pos.y >= top_y and pos.y < bottom_y then
                if Core.apply_multiplier(entity, multiplier, rng, cfg) then
                  processed_delta = processed_delta + 1
                end
              end
            end

            if processed_delta > 0 then
              rr.apply_processed_count = (rr.apply_processed_count or 0) + processed_delta
            end
          end

          surface_chunks[chunk_id] = current_gen
        end
      end
    end
  end

  if #queue == 0 then
    rr.apply_queue = {}
    rr.apply_total_count = nil

    if not is_maintenance then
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
    if rr.job_type ~= "maintenance" then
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
