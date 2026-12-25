class Garnet::Scene
  module Components
    # Apply a shared material to just this entity's 2D sprite.
    struct MaterialRef2D < Garnet::Component
      getter material : String

      def initialize(@material)
      end
    end

    # Filter the composited subtree after its own Effects and before its mask.
    struct PostProcessRef2D < Garnet::Component
      getter material : String

      def initialize(@material)
      end
    end
  end

  # A shared canvas pass. Tint and blend affect sprite draws only.
  record Material2D, pass : Graphics::CanvasShaderPass, tint : Garnet::Color = Garnet::Color::WHITE,
    blend : Graphics::DirectBlend = Graphics::DirectBlend::SourceOver do
    def primitive(sprite : Graphics::Components::Sprite) : Graphics::MeshPrimitive
      color = sprite.tint
      combined = Garnet::Color.new(color.red * tint.red, color.green * tint.green,
        color.blue * tint.blue, color.alpha * tint.alpha)
      material = Graphics::Material.new(sprite.region, tint: combined, effect: pass)
      Graphics::MeshPrimitive.new(Graphics::Draw.new(Graphics::Drawing::QUAD, material, blend: blend))
    end
  end

  # Per-world shared materials. Sample animated entries lazily once across
  # all sprites, viewports and cameras for a given simulation time.
  class MaterialLibrary2D
    @static = {} of String => Material2D
    @animated = {} of String => Proc(Float32, Material2D)
    @samples = {} of String => Material2D
    @seconds = 0.0

    def []=(id : String, material : Material2D) : Material2D
      @animated.delete(id)
      @samples.delete(id)
      @static[id] = material
    end

    def animate(id : String, &sample : Float32 -> Material2D) : Nil
      @static.delete(id)
      @samples.delete(id)
      @animated[id] = sample
    end

    def []?(id : String) : Material2D?
      @static[id]? || @samples[id]? || @animated[id]?.try do |sample|
        @samples[id] = sample.call(@seconds.to_f32)
      end
    end

    def delete(id : String) : Nil
      @static.delete(id)
      @animated.delete(id)
      @samples.delete(id)
    end

    def ids : Array(String)
      @static.keys + @animated.keys
    end

    def advance(seconds : Number) : Nil
      return if seconds == 0
      @seconds += seconds
      @samples.clear unless @samples.empty?
    end
  end
end
