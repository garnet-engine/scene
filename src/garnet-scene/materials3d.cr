class Garnet::Scene
  module Components
    # Draws the entity's meshes (`MeshDrawable3D`, `Drawables3D`) with shared
    # materials from the world's `MaterialLibrary3D`, looked up by ID each
    # frame, so editing a material changes every entity that uses it.
    #
    # *slots* names a material for each draw in order (an empty string keeps
    # that draw's own material); draws past the end, or with an empty slot,
    # use *material* when it is set. See `MaterialLibrary3D.merge` for which
    # settings a shared material replaces.
    #
    # ```
    # entity << MaterialRef3D.new("props.weathered_wood")
    # entity << MaterialRef3D.new(slots: ["props.wood", "", "props.brass"])
    # ```
    struct MaterialRef3D < Garnet::Component
      getter material : String?
      getter slots : Array(String)

      def initialize(@material : String? = nil, @slots : Array(String) = [] of String)
      end

      # The material ID for draw *index*, or `nil` to keep the draw's own.
      def material_for(index : Int32) : String?
        slot = @slots[index]?
        return slot if slot && !slot.empty?
        @material.try { |id| id.empty? ? nil : id }
      end
    end
  end

  # Shared 3D materials by ID, for `Components::MaterialRef3D`. Put one in a
  # World with `world.resource(MaterialLibrary3D) { MaterialLibrary3D.new }`
  # and keep it current: `SceneData` fills it from material assets and
  # updates it as they're edited. Extraction reads it every frame, so a
  # change shows on the next frame without touching the entities.
  class MaterialLibrary3D
    alias G = Garnet::Graphics

    @materials = {} of String => G::Material3D
    # Advances on every change.
    getter revision = 0_u64

    # Sets material *id*.
    def []=(id : String, material : G::Material3D) : G::Material3D
      unless @materials[id]? == material
        @materials[id] = material
        @revision += 1
      end
      material
    end

    # The material named *id*, or `nil`.
    def []?(id : String) : G::Material3D?
      @materials[id]?
    end

    # Removes material *id*.
    def delete(id : String) : Nil
      @revision += 1 if @materials.delete(id)
    end

    # The IDs of every material.
    def ids : Array(String)
      @materials.keys
    end

    # *draw*'s material as `Components::MaterialRef3D` *ref* replaces it for
    # draw *index*: the shared material, keeping the draw's own texture,
    # region, sampler and physical maps when the shared material has no
    # texture (so one material can dress differently textured meshes).
    # Unknown IDs keep the draw's material.
    def apply(ref : Components::MaterialRef3D, index : Int32, draw : G::Material3D) : G::Material3D
      id = ref.material_for(index) || return draw
      shared = @materials[id]? || return draw
      MaterialLibrary3D.merge(shared, draw)
    end

    # *shared* in place of *draw*. When *shared* has a texture it wins whole;
    # otherwise *draw*'s texture, region, sampler and physical maps stay and
    # everything else comes from *shared*.
    def self.merge(shared : G::Material3D, draw : G::Material3D) : G::Material3D
      return shared if shared.texture || draw.texture.nil? && draw.physical.nil?
      G::Material3D.new(shared.tint, draw.texture, draw.sampler, shared.alpha, shared.cutoff, shared.unlit?, shared.double_sided?,
        region: draw.region, program: shared.program, parameters: shared.parameters, casts_shadow: shared.casts_shadow?,
        physical: shared.physical || draw.physical, outline_pixels: shared.outline_pixels,
        outline_distance: shared.outline_distance, soft_depth: shared.soft_depth,
        reads_scene_depth: shared.reads_scene_depth?, depth_write: shared.depth_write?,
        receives_planar_reflection: shared.receives_planar_reflection?)
    end
  end
end
