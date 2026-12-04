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

    # Lights the entity's meshes (`MeshDrawable3D`, `LODGroup3D`,
    # `Drawables3D`) with baked lightmaps (`Graphics::Lightmap3D`) in place
    # of ambient and probe light, on top of whatever material they draw
    # with, `MaterialRef3D` included.
    #
    # *slots* gives draw *index* its own lightmap (nil keeps *lightmap*), as
    # when each mesh of a model has its own rectangle in the atlas. The
    # meshes need lightmap UVs (UV set 1 by default): draw the meshes a
    # `Graphics::LightmapBaker.bake_instances` bake returns.
    #
    # ```
    # bake = Graphics::LightmapBaker.bake_instances(instances, lights, settings)
    # entity << MeshDrawable3D.new(bake.meshes[0], material)
    # entity << Lightmapped3D.new(bake.lightmap(0))
    # ```
    struct Lightmapped3D < Garnet::Component
      getter lightmap : Graphics::Lightmap3D?
      getter slots : Array(Graphics::Lightmap3D?)

      def initialize(@lightmap : Graphics::Lightmap3D? = nil, @slots : Array(Graphics::Lightmap3D?) = [] of Graphics::Lightmap3D?)
      end

      # The lightmap for draw *index*, or `nil` to leave it unlit by one.
      def lightmap_for(index : Int32) : Graphics::Lightmap3D?
        @slots[index]? || @lightmap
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

    # *shared* in place of *draw*. When *shared* has a texture it wins whole,
    # with the UV set it samples; otherwise *draw*'s texture, region,
    # sampler, UV set and physical maps stay and everything else comes from
    # *shared*. A shared material without a program keeps *draw*'s program
    # and parameters, so a plain material leaves a model's shading program
    # (such as stylized lighting) alone, and one without a lightmap keeps
    # *draw*'s, which belongs to the instance rather than the material.
    def self.merge(shared : G::Material3D, draw : G::Material3D) : G::Material3D
      keep_program = shared.program.nil? && !draw.program.nil?
      lightmap = shared.lightmap || draw.lightmap
      if (shared.texture || draw.texture.nil? && draw.physical.nil?) && !keep_program
        return lit(shared, lightmap)
      end
      texture, region, sampler, physical, uv_set = if shared.texture
                                                     {shared.texture, shared.region, shared.sampler, shared.physical, shared.uv_set}
                                                   else
                                                     {draw.texture, draw.region, draw.sampler, shared.physical || draw.physical, draw.uv_set}
                                                   end
      program, parameters = keep_program ? {draw.program, draw.parameters} : {shared.program, shared.parameters}
      G::Material3D.new(shared.tint, texture, sampler, shared.alpha, shared.cutoff, shared.unlit?, shared.double_sided?,
        region: region, program: program, parameters: parameters, casts_shadow: shared.casts_shadow?,
        physical: physical, outline_pixels: shared.outline_pixels,
        outline_distance: shared.outline_distance, soft_depth: shared.soft_depth,
        reads_scene_depth: shared.reads_scene_depth?, depth_write: shared.depth_write?,
        receives_planar_reflection: shared.receives_planar_reflection?, uv_set: uv_set, lightmap: lightmap)
    end

    private def self.lit(material : G::Material3D, lightmap : G::Lightmap3D?) : G::Material3D
      material.lightmap == lightmap ? material : material.with_lightmap(lightmap)
    end
  end
end
