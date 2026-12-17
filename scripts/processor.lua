local Core = require("scripts.core")
local Processor = {}

function Processor.apply_rich_resources_in_area(surface, area, rng, cfg)
  if not surface or not surface.valid then return end
  if not storage or not storage.richResources then return end

  cfg = cfg or Core.get_config(false)
  local multiplier = storage.richResources.multiplier or 1
  if not Core.has_active_effect(multiplier, cfg, false) then return end

  local cx = math.floor(area.left_top.x / 32)
  local cy = math.floor(area.left_top.y / 32)
  if not surface.is_chunk_generated({cx, cy}) then return end

  local surface_idx = surface.index
  local chunk_id = cx .. "_" .. cy

  storage.richResources.processed_chunks = storage.richResources.processed_chunks or {}
  storage.richResources.processed_chunks[surface_idx] = storage.richResources.processed_chunks[surface_idx] or {}

  local current_gen = storage.richResources.generation or 1
  local base_gen = storage.richResources.base_generation or 1
  local chunk_gen = storage.richResources.processed_chunks[surface_idx][chunk_id] or 0

  if chunk_gen >= base_gen then return end -- 現在のリセット世代で既に処理済み

  local entities = surface.find_entities_filtered{area = area, type = "resource"}
  if #entities > 0 then
    if not rng and cfg.randomness > 0 then
      rng = Core.create_chunk_rng(surface, cx, cy, base_gen)
    end

    local left_x, top_y = area.left_top.x, area.left_top.y
    local right_x, bottom_y = area.right_bottom.x, area.right_bottom.y

    for i = 1, #entities do
      local entity = entities[i]
      local pos = entity.position
      -- エンティティの中心が厳密にチャンク内にある場合のみ処理（境界線での重複処理を防止）
      if pos.x >= left_x and pos.x < right_x and
         pos.y >= top_y and pos.y < bottom_y then
        Core.apply_multiplier(entity, multiplier, rng, cfg)
      end
    end
  end

  -- チャンクを処理済みとしてマーク
  storage.richResources.processed_chunks[surface_idx][chunk_id] = current_gen
end

return Processor
