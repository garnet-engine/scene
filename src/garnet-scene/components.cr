class Garnet::Scene
  module Components
    # Generated full affine frame (skeletal sockets, imported transforms).
    # Composition order is Placement * Affine * authored Transform.
    struct Affine < Garnet::Component
      getter matrix : Garnet::Math::Mat4

      def initialize(@matrix)
        unless (0..3).all? { |r| (0..3).all? { |c| matrix[r, c].finite? } } &&
               matrix[2, 0] == 0 && matrix[2, 1] == 0 && matrix[2, 2] == 1 && matrix[2, 3] == 0 &&
               matrix[3, 0] == 0 && matrix[3, 1] == 0 && matrix[3, 2] == 0 && matrix[3, 3] == 1 &&
               matrix[0, 2] == 0 && matrix[1, 2] == 0
          raise ArgumentError.new("Expected finite 2D affine frame")
        end
      end
    end

    # Generated positioning (for example layout) precedes authored transforms.
    struct Placement < Garnet::Component
      getter x : Float32, y : Float32

      def initialize(x : Number = 0, y : Number = 0)
        @x = x.to_f32
        @y = y.to_f32
        raise ArgumentError.new("Placement must be finite") unless @x.finite? && @y.finite?
      end

      def matrix : Garnet::Math::Mat4
        Garnet::Math::Mat4.identity.translate(x, y)
      end
    end

    struct Visibility < Garnet::Component
      getter? visible : Bool

      def initialize(@visible = true)
      end
    end

    # Authored 2D translation, rotation (radians, clockwise on a Y-down
    # screen) and scale. Applied last in the local composition.
    #
    # ```
    # entity << Transform.new(x: 40, y: 12, angle: 0.5, scale_x: 2)
    # entity << Transform.new(x: 40, y: 12, scale: 2) # uniform scale
    # ```
    struct Transform < Garnet::Component
      getter x : Float32, y : Float32, angle : Float32, scale_x : Float32, scale_y : Float32

      def initialize(x : Number = 0, y : Number = 0, angle : Number = 0, scale_x : Number = 1, scale_y : Number = 1)
        @x, @y, @angle = x.to_f32, y.to_f32, angle.to_f32
        @scale_x, @scale_y = scale_x.to_f32, scale_y.to_f32
        raise ArgumentError.new("Transform must be finite") unless {@x, @y, @angle, @scale_x, @scale_y}.all?(&.finite?)
      end

      # Creates a transform with a uniform *scale*.
      def self.new(*, x : Number = 0, y : Number = 0, angle : Number = 0, scale : Number) : self
        new(x, y, angle, scale, scale)
      end

      # Creates a transform at *position*.
      def self.new(position : Garnet::Math::Vec2, angle : Number = 0, scale : Garnet::Math::Vec2 | Number = 1) : self
        sx, sy = scale.is_a?(Number) ? {scale, scale} : {scale.x, scale.y}
        new(position.x, position.y, angle, sx, sy)
      end

      # Translation as a vector.
      def position : Garnet::Math::Vec2
        Garnet::Math::Vec2.new(x, y)
      end

      # Per-axis scale as a vector.
      def scale : Garnet::Math::Vec2
        Garnet::Math::Vec2.new(scale_x, scale_y)
      end

      # Returns a copy moved to *position*.
      def with_position(position : Garnet::Math::Vec2) : self
        self.class.new(position.x, position.y, angle, scale_x, scale_y)
      end

      # Returns a copy moved by *offset*.
      def translated(offset : Garnet::Math::Vec2) : self
        with_position(position + offset)
      end

      # Returns a copy rotated so its local +X axis points at *target*
      # (in the parent's space). Unchanged when *target* is the position.
      def look_at(target : Garnet::Math::Vec2) : self
        direction = target - position
        return self if direction.zero?
        self.class.new(x, y, direction.angle, scale_x, scale_y)
      end

      def matrix : Garnet::Math::Mat4
        Scene.trs_2d(x, y, angle, scale_x, scale_y)
      end
    end

    # Draw-order key among siblings: higher `z` draws first (further back).
    # Siblings without `Z` count as zero; ties keep insertion order.
    struct Z < Garnet::Component
      getter z : Float32

      def initialize(z : Number)
        @z = z.to_f32
        raise ArgumentError.new("Z must be finite") unless @z.finite?
      end
    end
  end
end

module Garnet::Graphics::Components
  struct Picture < Garnet::Component
    getter drawing : Graphics::Drawing

    def initialize(@drawing)
    end
  end

  struct Drawable < Garnet::Component
    getter primitive : Primitive

    def initialize(@primitive)
    end
  end

  struct MeshDrawable < Garnet::Component
    getter mesh : Mesh
    getter material : Material

    def initialize(@mesh, @material)
    end
  end

  # Draws a texture region as a *width* by *height* quad.
  #
  # *anchor_x* and *anchor_y* are fractions of the size (0.5, 0.5 centers the
  # sprite on its entity). *flip_x* and *flip_y* mirror the image inside its
  # rectangle without moving the rectangle.
  #
  # ```
  # entity << Sprite.new(region, anchor_x: 0.5, anchor_y: 1, flip_x: facing_left)
  # ```
  struct Sprite < Garnet::Component
    getter region : TextureRegion
    getter width : Float32, height : Float32, anchor_x : Float32, anchor_y : Float32
    getter tint : Garnet::Color
    getter? flip_x : Bool, flip_y : Bool
    @primitive : MeshPrimitive
    @primitive_region : TextureRegion
    @primitive_tint : Garnet::Color

    def initialize(@region, width : Number? = nil, height : Number? = nil, anchor_x : Number = 0, anchor_y : Number = 0,
                   @tint = Garnet::Color::WHITE, *, @flip_x = false, @flip_y = false)
      @width = width.try(&.to_f32) || region.width.to_f32
      @height = height.try(&.to_f32) || region.height.to_f32
      @anchor_x, @anchor_y = anchor_x.to_f32, anchor_y.to_f32
      raise ArgumentError.new("Sprite dimensions must be finite and nonnegative") unless {@width, @height}.all? { |v| v.finite? && v >= 0 }
      raise ArgumentError.new("Sprite anchor must be finite") unless @anchor_x.finite? && @anchor_y.finite?
      @primitive_region = region
      @primitive_tint = tint
      @primitive = MeshPrimitive.new(Draw.new(Drawing::QUAD, Material.new(region, tint: tint)))
    end

    # Returns a sprite showing *region* with every other setting kept.
    def with_region(region : TextureRegion) : self
      Sprite.new(region, width, height, anchor_x, anchor_y, tint, flip_x: flip_x?, flip_y: flip_y?)
    end

    # :nodoc:
    # Field assignment for `copy_with`, `Mut#set` and `Mut` setters. Rebuilds
    # the cached quad primitive once when the region or tint changes, so
    # extraction keeps reusing it instead of allocating one per frame.
    def __garnet_assign(**fields : **T) forall T
      {% for key in T.keys %}
        {% unless @type.instance_vars.any? { |ivar| ivar.name.stringify == key.stringify } %}
          {% raise "#{@type} has no field named #{key}" %}
        {% end %}
        @{{key.id}} = ::Garnet::Component.coerce(fields[{{key.symbolize}}], typeof(@{{key.id}}))
      {% end %}
      {% if T.keys.any? { |key| %w(region tint).includes?(key.stringify) } %}
        refresh_primitive
      {% end %}
      self
    end

    # :nodoc:
    # Shared quad primitive for this region and tint.
    def primitive : MeshPrimitive
      if @primitive_region == @region && @primitive_tint == @tint
        @primitive
      else
        # Unreachable through the component API; kept for safety.
        MeshPrimitive.new(Draw.new(Drawing::QUAD, Material.new(@region, tint: @tint)))
      end
    end

    private def refresh_primitive : Nil
      return if @primitive_region == @region && @primitive_tint == @tint
      @primitive_region = @region
      @primitive_tint = @tint
      @primitive = MeshPrimitive.new(Draw.new(Drawing::QUAD, Material.new(@region, tint: @tint)))
    end

    # Compares the visible settings; the cached primitive is not part of a
    # sprite's value.
    def ==(other : Sprite) : Bool
      region == other.region && width == other.width && height == other.height && anchor_x == other.anchor_x &&
        anchor_y == other.anchor_y && tint == other.tint && flip_x? == other.flip_x? && flip_y? == other.flip_y?
    end

    # Maps the unit quad to the sprite rectangle, including anchor and flips.
    def placement(world : Garnet::Math::Mat4) : Garnet::Math::Mat4
      sx = flip_x? ? -width : width
      sy = flip_y? ? -height : height
      ox = flip_x? ? (1_f32 - anchor_x) * width : -anchor_x * width
      oy = flip_y? ? (1_f32 - anchor_y) * height : -anchor_y * height
      local = Garnet::Math::Mat4.identity
      local[0, 0] = sx
      local[1, 1] = sy
      local[0, 3] = ox
      local[1, 3] = oy
      world * local
    end
  end

  struct Effects < Garnet::Component
    getter chain : EffectChain

    def initialize(@chain)
    end
  end

  struct Blend < Garnet::Component
    getter mode : BlendMode

    def initialize(@mode = BlendMode::Normal)
    end
  end

  struct Layer < Garnet::Component
    getter opacity : Float32

    def initialize(@opacity = 1_f32)
      raise ArgumentError.new("Opacity must be finite and within 0..1") unless opacity.finite? && (0_f32..1_f32).includes?(opacity)
    end
  end

  # Mask source must be a direct child; it is an input, not ordinary color output.
  struct Mask < Garnet::Component
    getter source : Garnet::Entity
    getter mode : MaskMode
    getter? inverted : Bool

    def initialize(@source, @mode = MaskMode::Alpha, @inverted = false)
    end
  end

  struct Clip < Garnet::Component
    getter primitive : Primitive

    def initialize(@primitive)
    end
  end

  struct Viewport < Garnet::Component
    getter target : RenderTarget

    def initialize(width : Int32, height : Int32)
      @target = RenderTarget.new(width, height)
    end
  end

  # Samples another viewport's current extracted contents on an arbitrary mesh.
  struct Surface < Garnet::Component
    getter source : Garnet::Entity
    getter mesh : Mesh

    def initialize(@source, @mesh = Drawing::QUAD)
    end
  end

  # Live viewport content painted on a primitive; normal scene geometry and
  # composition semantics apply to both the source subtree and consumer.
  struct Pattern < Garnet::Component
    getter source : Garnet::Entity
    getter primitive : Primitive
    getter mapping : PatternMapping?

    def initialize(@source, @primitive, @mapping = nil)
    end
  end
end
