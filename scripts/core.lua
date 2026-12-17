local Core = {}

local MAX_RESOURCE_AMOUNT = 4294967295
local VANILLA_OIL_NORMAL_AMOUNT = 300000

-- Read runtime settings once per tick/batch to avoid C++ <-> Lua bridge overhead per entity
function Core.get_config(is_maintenance)
    local g = settings.global
    local maint = is_maintenance and true or false
    return {
        randomness = (g["rich-resources-randomness-factor"] and g["rich-resources-randomness-factor"].value) or 0,
        -- Skip distance bonus during maintenance so already-processed distant patches are not multiplied by distance twice
        dist_enabled = (not maint) and (g["richresources-enable-distance-bonus"] and g["richresources-enable-distance-bonus"].value) or false,
        dist_interval = (g["richresources-distance-interval"] and g["richresources-distance-interval"].value) or 1000,
        dist_rate = (g["richresources-distance-rate"] and g["richresources-distance-rate"].value) or 0.5,
        infinite_min_base = (g["rich-resources-infinite-min-base"] and g["rich-resources-infinite-min-base"].value) or 30000,
        finite_min_base = (g["rich-resources-finite-min-base"] and g["rich-resources-finite-min-base"].value) or 1,
        is_maintenance = maint
    }
end

-- Check whether processing can change resource amounts (supports multiplier == 1 when distance bonus, randomness, or min_base is active)
function Core.has_active_effect(multiplier, cfg, include_infinite_min)
    if not multiplier then return false end
    if multiplier ~= 1 then return true end
    cfg = cfg or Core.get_config(false)
    if cfg.randomness > 0 then return true end
    if cfg.dist_enabled then return true end
    if not cfg.is_maintenance then
        if cfg.finite_min_base > 1 then return true end
        if include_infinite_min and cfg.infinite_min_base > 1 then return true end
    end
    return false
end

-- Deterministic per-chunk RNG seed (uint32) shared across Processor and Worker.
-- Salted by generation (> 1) so repeated Additional Multiplier runs do not bias the same tiles in the same direction.
function Core.create_chunk_rng(surface, chunk_x, chunk_y, generation)
    local seed = 12345
    if surface and surface.map_gen_settings and surface.map_gen_settings.seed then
        seed = surface.map_gen_settings.seed
    end
    local gen_offset = ((generation or 1) - 1) * 0x9E3779B9
    local unique_seed = (seed + chunk_x * 0x1F1F + chunk_y * 0x7373 + gen_offset) % 0x100000000
    return game.create_random_generator(unique_seed)
end

function Core.apply_multiplier(entity, base_multiplier, rng, cfg)
    if not entity or not entity.valid then return false end

    cfg = cfg or Core.get_config(false)
    local multiplier = base_multiplier

    local randomness = cfg.randomness
    if randomness > 0 then
        local r_val
        if rng then
            r_val = rng()
        else
            -- Safe deterministic uint32 fallback (handles negative/fractional coordinates without error or x+y symmetry)
            local pos = entity.position
            local px = math.floor(pos.x * 100)
            local py = math.floor(pos.y * 100)
            local seed = (px * 0x1F1F + py * 0x7373) % 0x100000000
            r_val = game.create_random_generator(seed)()
        end

        local variance = (r_val * 2.0) - 1.0
        local offset = variance * randomness
        multiplier = multiplier * (1.0 + offset)
    end

    if cfg.dist_enabled then
        local pos = entity.position
        if pos then
            local interval = cfg.dist_interval
            if interval > 0 then
                local dist = math.sqrt(pos.x * pos.x + pos.y * pos.y)
                local bonus_factor = math.floor(dist / interval) * cfg.dist_rate
                multiplier = multiplier * (1.0 + bonus_factor)
            end
        end
    end

    local base = entity.amount
    local proto = entity.prototype
    -- Only raise up to min_base when base_multiplier >= 1 so scarcity multipliers (< 1) never increase depleted resources
    local apply_min_base = (base_multiplier >= 1)

    if apply_min_base then
        if proto.infinite_resource then
            local min_base = cfg.infinite_min_base
            -- Scale min_base relative to prototype's normal_resource_amount so Space Age / modded infinite ores
            -- with small normal amounts (e.g. 100 or 300 instead of crude-oil's 300,000) are not inflated 300x
            local normal = proto.normal_resource_amount
            if normal and normal > 0 and normal ~= VANILLA_OIL_NORMAL_AMOUNT then
                min_base = math.max(1, math.floor(min_base * (normal / VANILLA_OIL_NORMAL_AMOUNT)))
            end
            if base < min_base then base = min_base end
        else
            local min_base = cfg.finite_min_base
            if base < min_base then base = min_base end
        end
    end

    local new_amount = math.floor(base * multiplier)
    if new_amount < 1 then new_amount = 1 end
    entity.amount = math.min(new_amount, MAX_RESOURCE_AMOUNT)

    return true
end

return Core
