local Core = require("scripts.core")

local Debug = {}

local function get_active_player()
  if game.player and game.player.valid then
    return game.player
  end
  if game.connected_players and #game.connected_players > 0 then
    return game.connected_players[1]
  end
  return game.get_player(1)
end

local function bool_locale(val)
  return val and {"message.rich-resources-bool-true"} or {"message.rich-resources-bool-false"}
end

local function job_type_locale(job_type)
  if not job_type then
    return {"message.rich-resources-job-type-none"}
  end
  if job_type == "maintenance" then
    return {"message.rich-resources-job-type-maintenance"}
  end
  return {"message.rich-resources-job-type-unknown"}
end

-- Factorio 2.1 (collision_mask.layers["water_tile"]) 対応の水場判定
local function is_water_tile(tile)
  if not (tile and tile.valid) then return false end
  if tile.collides_with and tile.collides_with("water_tile") then
    return true
  end
  local mask = tile.prototype and tile.prototype.collision_mask
  if mask and mask.layers and mask.layers["water_tile"] then
    return true
  end
  return tile.name == "water" or tile.name == "deepwater"
end

function Debug.register()
  -- ゲーム内で /c remote.call("RichResourcesDebug", "コマンド名", 引数...) で呼び出せます
  remote.add_interface("RichResourcesDebug", {

    -- 選択中のエンティティに倍率を適用するテスト
    -- 使用例: /c remote.call("RichResourcesDebug", "apply", 10)
    apply = function(multiplier)
      local player = get_active_player()
      if not player or not player.selected then
        game.print({"message.rich-resources-debug-select-entity"})
        return
      end

      local entity = player.selected
      if entity.type ~= "resource" then
        game.print({"message.rich-resources-debug-not-resource"})
        return
      end

      local m = tonumber(multiplier) or 2.0
      local entity_label = entity.localised_name or entity.name
      game.print({"message.rich-resources-debug-apply-start", m, entity_label, entity.amount})

      local rng = game.create_random_generator()
      local result = Core.apply_multiplier(entity, m, rng)

      if result then
        game.print({"message.rich-resources-debug-apply-success", entity.amount})
      else
        game.print({"message.rich-resources-debug-apply-failed"})
      end
    end,

    -- グローバル変数の状態確認
    -- 使用例: /c remote.call("RichResourcesDebug", "status")
    status = function()
      local rr = storage and storage.richResources
      if rr then
        game.print({"message.rich-resources-debug-status-header"})
        local gen_str = tostring(rr.generation) .. " (base: " .. tostring(rr.base_generation or 1) .. ")"
        game.print({"message.rich-resources-debug-status-generation", gen_str})
        game.print({"message.rich-resources-debug-status-multiplier", tostring(rr.multiplier)})
        game.print({"message.rich-resources-debug-status-maintenance", bool_locale(rr.job_type == "maintenance")})

        local chunk_count = 0
        if rr.processed_chunks then
          for _, surface_chunks in pairs(rr.processed_chunks) do
            for _ in pairs(surface_chunks) do
              chunk_count = chunk_count + 1
            end
          end
        end
        game.print({"message.rich-resources-debug-status-chunks", chunk_count})
        game.print({"message.rich-resources-debug-status-delayed", (rr.delayed_chunks and #rr.delayed_chunks or 0)})
        game.print({"message.rich-resources-debug-status-queue", (rr.apply_queue and #rr.apply_queue or 0)})
        game.print({"message.rich-resources-debug-status-pending", job_type_locale(rr.pending_job and rr.pending_job.type)})
      else
        game.print({"message.rich-resources-debug-status-uninitialized"})
      end
    end,

    -- 選択中のエンティティが属するチャンクの処理済み記録をリセット（再適用テスト用）
    -- 使用例: /c remote.call("RichResourcesDebug", "reset_entity")
    reset_entity = function()
      local player = get_active_player()
      if not player or not player.selected then
        game.print({"message.rich-resources-debug-select-entity"})
        return
      end
      local entity = player.selected
      local rr = storage and storage.richResources
      if not (rr and rr.processed_chunks) then
        game.print({"message.rich-resources-debug-chunks-empty"})
        return
      end

      local cx = math.floor(entity.position.x / 32)
      local cy = math.floor(entity.position.y / 32)
      local chunk_id = cx .. "_" .. cy
      local surface_chunks = rr.processed_chunks[entity.surface.index]

      if surface_chunks and surface_chunks[chunk_id] then
        surface_chunks[chunk_id] = nil
        game.print({"message.rich-resources-debug-chunk-reset-done", chunk_id})
      else
        game.print({"message.rich-resources-debug-chunk-not-found", chunk_id})
      end
    end,

    -- 自動生成・検証テスト（統合版）
    -- テスト結果は script-output/RichResources_test.log にも実行プレイヤーの言語で出力されます
    -- 使用例: /c remote.call("RichResourcesDebug", "autotest")
    autotest = function(target_distance)
      local player = get_active_player()
      if not player then return end
      local surface = player.surface
      local original_pos = player.position
      local dist = tonumber(target_distance) or 5000

      local log_file = "RichResources_test.log"

      local function write_to_disk(data, append)
        if helpers and helpers.write_file then
          helpers.write_file(log_file, data, append, player.index)
        end
      end

      local function log(localised_msg)
        game.print(localised_msg)
        write_to_disk({"", localised_msg, "\n"}, true)
      end

      write_to_disk({"", {"message.rich-resources-debug-autotest-start"}, "\n"}, false)
      game.print({"message.rich-resources-debug-autotest-start"})

      local function run_test_suite(location_locale)
        local current_pos = player.position
        log({
          "message.rich-resources-debug-autotest-suite",
          location_locale,
          math.floor(current_pos.x + 0.5),
          math.floor(current_pos.y + 0.5)
        })

        local function run_case(case_locale, offset_x, initial_amount, multiplier)
          -- 本物の鉱石を破壊しないよう、周囲で資源が存在しないタイルを探す
          local target_pos = nil
          for dy = 0, 20, 2 do
            local candidate = {x = current_pos.x + offset_x, y = current_pos.y + dy}
            surface.request_to_generate_chunks(candidate, 0)
            surface.force_generate_chunk_requests()
            local existing = surface.find_entities_filtered{position = candidate, radius = 1, type = "resource"}
            if #existing == 0 then
              target_pos = candidate
              break
            end
          end

          if not target_pos then
            log({"message.rich-resources-debug-case-skip", case_locale})
            return
          end

          local tile = surface.get_tile(target_pos)
          if is_water_tile(tile) then
            local tiles = {}
            for dx = -1, 1 do
              for dy = -1, 1 do
                table.insert(tiles, {name = "landfill", position = {x = target_pos.x + dx, y = target_pos.y + dy}})
              end
            end
            surface.set_tiles(tiles)
            local fishes = surface.find_entities_filtered{
              area = {{target_pos.x - 1, target_pos.y - 1}, {target_pos.x + 1, target_pos.y + 1}},
              type = "fish"
            }
            for _, f in pairs(fishes) do f.destroy() end
            log({"message.rich-resources-debug-landfilled", target_pos.x})
          end

          local entity = surface.create_entity{name = "iron-ore", position = target_pos, amount = initial_amount}
          if not entity then
            log({"message.rich-resources-debug-case-skip", case_locale})
            return
          end

          local cfg = Core.get_config(false)
          local base_amount = math.max(initial_amount, cfg.finite_min_base)
          local expected = math.floor(base_amount * multiplier)
          local dist_bonus_msg = ""
          if cfg.dist_enabled and cfg.dist_interval > 0 then
            local d_val = math.sqrt(target_pos.x ^ 2 + target_pos.y ^ 2)
            local bonus = math.floor(d_val / cfg.dist_interval) * cfg.dist_rate
            expected = math.floor(base_amount * multiplier * (1.0 + bonus))
            dist_bonus_msg = {
              "",
              " ",
              {
                "message.rich-resources-debug-dist-bonus-info",
                math.floor(d_val + 0.5),
                math.floor(bonus * 100 + 0.5)
              }
            }
          end

          local rng = game.create_random_generator(12345)
          Core.apply_multiplier(entity, multiplier, rng, cfg)
          local result = entity.amount
          -- 失敗ケースでもテスト用鉱石がマップに残って次ティックで再処理されないよう必ず破棄する
          entity.destroy()

          if cfg.randomness > 0 then
            log({"message.rich-resources-debug-case-pass-random", case_locale, initial_amount, result, expected, dist_bonus_msg})
          elseif result == expected then
            log({"message.rich-resources-debug-case-pass", case_locale, initial_amount, result, dist_bonus_msg})
          else
            log({"message.rich-resources-debug-case-fail", case_locale, initial_amount, result, expected, dist_bonus_msg})
          end
        end

        local function safe_run_case(case_locale, off, init, mult)
          local status, err = pcall(function() run_case(case_locale, off, init, mult) end)
          if not status then
            log({"message.rich-resources-debug-case-error", case_locale, tostring(err)})
          end
        end

        safe_run_case({"message.rich-resources-debug-case-normal"}, 2, 1000, 2)
        safe_run_case({"message.rich-resources-debug-case-high"}, 4, 1000, 10)
        safe_run_case({"message.rich-resources-debug-case-small"}, 6, 10, 2)
      end

      run_test_suite({"message.rich-resources-debug-location-current"})

      local tp_pos = {x = dist, y = 0}
      log({"message.rich-resources-debug-autotest-move", dist})

      surface.request_to_generate_chunks(tp_pos, 1)
      surface.force_generate_chunk_requests()

      local tile = surface.get_tile(tp_pos)
      if is_water_tile(tile) then
        surface.set_tiles({{name = "landfill", position = tp_pos}})
      end
      player.teleport(tp_pos)

      run_test_suite({"message.rich-resources-debug-location-distant"})

      log({"message.rich-resources-debug-autotest-return"})
      player.teleport(original_pos)
      log({"message.rich-resources-debug-autotest-end"})
    end,

    -- 遠方にテレポートする (距離ボーナステスト用)
    -- 使用例: /c remote.call("RichResourcesDebug", "tp", 5000)
    tp = function(distance)
      local player = get_active_player()
      if not player then return end

      local d = tonumber(distance) or 1000
      local target_pos = {x = d, y = 0}
      local safe_pos = player.surface.find_non_colliding_position("character", target_pos, 50, 1)

      if safe_pos then
        player.teleport(safe_pos)
        game.print({"message.rich-resources-debug-tp-safe", d})
        player.surface.request_to_generate_chunks(safe_pos, 2)
      else
        player.teleport(target_pos)
        game.print({"message.rich-resources-debug-tp-forced"})
      end
    end
  })
end

return Debug
