local Core = require("scripts.core")
local Processor = {}

function Processor.apply_rich_resources_in_area(surface, area, rng, cfg)
  if not surface or not surface.valid then return end
  local rr = storage and storage.richResources
  if not rr then return end

  cfg = cfg or Core.get_config("initial")
  local multiplier = rr.multiplier or 1
  if not Core.has_active_effect(multiplier, cfg, false) then return end

  local cx = math.floor(area.left_top.x / 32)
  local cy = math.floor(area.left_top.y / 32)
  if not surface.is_chunk_generated({cx, cy}) then return end

  local surface_idx = surface.index
  local chunk_id = cx .. "_" .. cy

  rr.processed_chunks = rr.processed_chunks or {}
  local surface_chunks = rr.processed_chunks[surface_idx]
  if not surface_chunks then
    surface_chunks = {}
    rr.processed_chunks[surface_idx] = surface_chunks
  end

  if surface_chunks[chunk_id] ~= nil then return end -- 既に処理済み

  local entities = surface.find_entities_filtered{area = area, type = "resource"}
  if #entities > 0 then
    if not rng and cfg.randomness > 0 then
      rng = Core.create_chunk_rng(surface, cx, cy, rr.reset_count or 1)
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

  -- このチャンクに適用した基本倍率を記録（後で基本倍率を変更した際の自動差分計算に使用）
  surface_chunks[chunk_id] = multiplier
end

return Processor
