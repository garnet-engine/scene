class Garnet::Scene
  # A Terrain Layer shader reserves the occlusion sampler for the linear
  # splat map and a final float4 for scale, slope, water height and flags.
  record TerrainSurface, splat : Graphics::MaterialMap3D?, scale : Float32, slope : Float32, water : Float32? do
    alias G = Garnet::Graphics
    FIELD = "mgTerrainState"

    def parameters(base : G::ShaderParameters, field : G::ShaderField)
      flags = (splat ? 1 : 0) + (water ? 2 : 0)
      base.with(field, [scale, slope, water || 0_f32, flags.to_f32])
    end

    def physical(base : G::PhysicalMaterial3D?)
      values = base || G::PhysicalMaterial3D.new
      maps = values.shader_maps
      if maps && maps.slot5
        maps = G::ShaderMaps3D.new(slot3: maps.slot3, slot4: maps.slot4, slot6: maps.slot6)
      end
      G::PhysicalMaterial3D.new(values.metallic, values.roughness, values.emission,
        metallic_roughness_map: values.metallic_roughness_map, normal_map: values.normal_map,
        normal_scale: values.normal_scale, occlusion_map: splat, occlusion_strength: values.occlusion_strength,
        emissive_map: values.emissive_map, shader_maps: maps)
    end
  end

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
    def apply(ref : Components::MaterialRef3D, index : Int32, draw : G::Material3D, entity : Entity? = nil) : G::Material3D
      id = ref.material_for(index) || return draw
      shared = @materials[id]? || return draw
      if draw.program == G::Materials3D::FIRE_PARTICLE_PROGRAM && (program = shared.program) && (field = draw_field(program, PARTICLE_FIELD))
        return particle_material(shared, draw, field)
      end
      if entity && (program = shared.program) && (field = draw_field(program, TerrainSurface::FIELD))
        if surface = entity.world.try(&.resource?(TerrainSampler)).try(&.surface?(entity.id))
          return MaterialLibrary3D.merge(shared, draw, surface, field)
        end
      end
      MaterialLibrary3D.merge(shared, draw)
    end

    PARTICLE_FIELD = "mgParticleState"

    # The native fire shader packs kind (int), age, seed and intensity.
    # Use kind + 1 so the zeroed graph block denotes a preview, even when
    # a flame starts with age, seed and intensity all zero.
    private def particle_material(shared, draw, field)
      params = shared.parameters || return draw
      native = draw.parameters || return draw
      state = native.with_bytes do |data|
        kind = IO::ByteFormat::LittleEndian.decode(Int32, data[0, 4])
        values = Array(Float32).new(3) { |i| IO::ByteFormat::LittleEndian.decode(Float32, data[4 + i * 4, 4]) }
        values << kind.to_f32 + 1_f32
      end
      a, b = draw.tint, shared.tint
      tint = Garnet::Color.new(a.red * b.red, a.green * b.green, a.blue * b.blue, a.alpha * b.alpha)
      MaterialLibrary3D.compose(shared, shared, shared, params.with(field, state), shared.physical, shared.lightmap, tint)
    end

    private def draw_field(program, name)
      field = program.parameter_fields.last? || return
      return unless field.name == name && field.type == "float4" && field.count.nil?
      field if MaterialLibrary3D.valid_tail?(program, field)
    end

    # A fragment program can opt into projection with a trailing std140
    # float4 array. Its size comes from the built-in projector's binding.
    PROJECTOR_FIELD   = "mgDecalProjector"
    PROJECTOR_VECTORS = G::Shaders::ProjectedDecal::ProjectedDecalParameters::SIZE // 16
    private record Block, bytes : Bytes

    # A generic mesh shader would shade the sides of the projector box.
    # Only plain materials and programs with the projector contract are safe.
    def self.projectable?(shared : G::Material3D) : Bool
      return false if shared.vertex
      program = shared.program || return true
      projector_layout?(program)
    end

    private def self.projector_layout?(program)
      field = program.parameter_fields.last? || return false
      return false unless field.name == PROJECTOR_FIELD && field.type == "float4" && field.count == PROJECTOR_VECTORS
      valid_tail?(program, field)
    end

    protected def self.valid_tail?(program, field)
      return false unless field.offset % 16 == 0 && field.offset.to_i64 + field.size == program.parameter_size
      program.parameter_fields.each_with_index do |other, index|
        break if index == program.parameter_fields.size - 1
        size = other.count ? other.stride.to_i64 * other.elements : other.size
        return false if other.name == field.name || other.offset.to_i64 + size > field.offset
      end
      true
    end

    # Use the first material slot on a Decal3D. The projector owns the box,
    # fade parameters and depth/blend state even when the shared asset is opaque.
    def apply_decal(ref : Components::MaterialRef3D, projector : G::Material3D) : G::Material3D
      return projector unless projector.program == G::Materials3D::PROJECTED_DECAL_PROGRAM
      id = ref.material_for(0) || return projector
      shared = @materials[id]? || return projector
      return projector unless MaterialLibrary3D.projectable?(shared)
      program = shared.program || projector.program
      params = projector.parameters
      if shared.program && (source = shared.parameters) && params
        bytes = source.bytes
        params.with_bytes { |data| bytes[bytes.size - data.size, data.size].copy_from(data) }
        params = G::ShaderParameters.new(Block.new(bytes))
      end
      a, b = projector.tint, shared.tint
      tint = Garnet::Color.new(a.red * b.red, a.green * b.green, a.blue * b.blue, a.alpha * b.alpha)
      base = shared.texture ? shared : projector
      G::Material3D.new(tint, base.texture, base.sampler, :blend, unlit: shared.unlit?, double_sided: false,
        region: base.region, program: program, parameters: params, casts_shadow: false,
        physical: decal_physical(shared, projector), reads_scene_depth: true, depth_write: false)
    end

    private def decal_physical(shared, projector)
      values = shared.physical || return projector.physical
      maps = projector.physical
      return values if shared.program || !maps
      G::PhysicalMaterial3D.new(values.metallic, values.roughness, values.emission,
        metallic_roughness_map: values.metallic_roughness_map || maps.metallic_roughness_map,
        normal_map: values.normal_map || maps.normal_map, normal_scale: values.normal_scale,
        occlusion_map: values.occlusion_map || maps.occlusion_map, occlusion_strength: values.occlusion_strength,
        emissive_map: values.emissive_map || maps.emissive_map)
    end

    # *shared* in place of *draw*. When *shared* has a texture it wins whole,
    # with the UV set it samples; otherwise *draw*'s texture, region,
    # sampler, UV set and physical maps stay and everything else comes from
    # *shared*. Both shader stages use the same parameter block, so keep
    # them together when a plain material inherits the model's shaders.
    # The instance lightmap survives unless explicitly replaced.
    def self.merge(shared : G::Material3D, draw : G::Material3D) : G::Material3D
      inherit_shaders = !shared.program && !shared.vertex && (draw.program || draw.vertex)
      lightmap = shared.lightmap || draw.lightmap
      if (shared.texture || draw.texture.nil? && draw.physical.nil?) && !inherit_shaders
        return lit(shared, lightmap)
      end
      source = shared.texture ? shared : draw
      shaders = inherit_shaders ? draw : shared
      compose(shared, source, shaders, shaders.parameters, shared.physical || source.physical, lightmap)
    end

    protected def self.merge(shared, draw, surface, field) : G::Material3D
      parameters = shared.parameters || return merge(shared, draw)
      compose(shared, shared.texture ? shared : draw, shared, surface.parameters(parameters, field),
        surface.physical(shared.physical), shared.lightmap || draw.lightmap)
    end

    protected def self.compose(shared, source, shaders, parameters, physical, lightmap, tint = shared.tint)
      G::Material3D.new(tint, source.texture, source.sampler, shared.alpha, shared.cutoff, shared.unlit?, shared.double_sided?,
        region: source.region, program: shaders.program, vertex: shaders.vertex, parameters: parameters,
        casts_shadow: shared.casts_shadow?,
        physical: physical, outline_pixels: shared.outline_pixels,
        outline_distance: shared.outline_distance, soft_depth: shared.soft_depth,
        reads_scene_depth: shared.reads_scene_depth?, depth_write: shared.depth_write?,
        receives_planar_reflection: shared.receives_planar_reflection?, uv_set: source.uv_set, lightmap: lightmap)
    end

    private def self.lit(material : G::Material3D, lightmap : G::Lightmap3D?) : G::Material3D
      material.lightmap == lightmap ? material : material.with_lightmap(lightmap)
    end
  end
end
