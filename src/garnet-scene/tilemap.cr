class Garnet::Scene
  module Components
    # Draws a `Graphics::TileMap` at the entity, with tile (0, 0) at the local
    # origin and one tile per `tile_width` by `tile_height` local units.
    #
    # When the extraction knows its visible output rectangle (a `Camera2D`
    # through `Scene::Plugin`, or `Scene#extract(root, camera)`), only the
    # columns and rows that can appear are drawn. Drawings for a visible range
    # are cached, so a still or slowly moving camera re-extracts cheaply.
    #
    # ```
    # world.spawn(Components::TileMap.new(map), Components::Transform.new(x: 0, y: 0))
    # ```
    struct TileMap < Garnet::Component
      # :nodoc:
      # Recently drawn ranges, most recent first (one per split-screen camera).
      class Cache
        LIMIT = 4
        @entries = [] of Tuple(Tuple(Int32, Int32, Int32, Int32), Graphics::Drawing)

        def fetch(key : Tuple(Int32, Int32, Int32, Int32), & : -> Graphics::Drawing) : Graphics::Drawing
          if index = @entries.index { |entry| entry[0] == key }
            entry = @entries.delete_at(index)
          else
            entry = {key, yield}
            @entries.pop if @entries.size >= LIMIT
          end
          @entries.unshift(entry)
          entry[1]
        end
      end

      getter map : Graphics::TileMap
      getter sampler : Graphics::Sampler
      @cache : Cache

      def initialize(@map, @sampler = Graphics::Sampler.new(filter: :nearest))
        @cache = Cache.new
      end

      # Columns and rows of the map that intersect the output rectangle
      # *bounds* when the map is drawn with *transform*.
      def visible_range(transform : Garnet::Math::Mat4, bounds : Tuple(Float32, Float32, Float32, Float32)) : Tuple(Int32, Int32, Int32, Int32)
        inverse = transform.inverse_affine_2d? || return {0, 0, 0, 0}
        x, y, width, height = bounds
        min_x = min_y = Float32::INFINITY
        max_x = max_y = -Float32::INFINITY
        { {x, y}, {x + width, y}, {x, y + height}, {x + width, y + height} }.each do |(px, py)|
          lx, ly = inverse.transform(px, py)
          min_x, max_x = {min_x, lx}.min, {max_x, lx}.max
          min_y, max_y = {min_y, ly}.min, {max_y, ly}.max
        end
        left = (min_x / map.tile_width).floor.clamp(0, map.width).to_i
        right = (max_x / map.tile_width).ceil.clamp(0, map.width).to_i
        top = (min_y / map.tile_height).floor.clamp(0, map.height).to_i
        bottom = (max_y / map.tile_height).ceil.clamp(0, map.height).to_i
        {left, right, top, bottom}
      end

      # :nodoc:
      def extract(transform : Garnet::Math::Mat4, output : DrawContext) : Nil
        key = if bounds = output.visible_bounds
                visible_range(transform, bounds)
              else
                {0, map.width, 0, map.height}
              end
        return if key[0] >= key[1] || key[2] >= key[3]
        drawing = @cache.fetch(key) { map.drawing(columns: key[0]...key[1], rows: key[2]...key[3], sampler: sampler) }
        output << Graphics::PictureOp.new(drawing, transform)
      end
    end
  end
end
