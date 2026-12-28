require "spec"
require "../src/garnet-scene"

private alias MatM = Garnet::Math
private alias MatG = Garnet::Graphics
private alias MatC = Garnet::Scene::Components

private def triangle : MatG::Mesh3D
  MatG::Mesh3D.new(MatG::Stream(Float32).new([-1_f32, 0_f32, 0_f32, 1_f32, 0_f32, 0_f32, 0_f32, 1_f32, 0_f32]),
    MatG::Stream(UInt32).new([0_u32, 1_u32, 2_u32]))
end

describe Garnet::Scene::MaterialLibrary3D do
  it "draws an entity's meshes with shared materials looked up every frame" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    root = world.create
    camera = world.create(root)
    camera << MatC::Transform3D.new(position: MatM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << MatC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    model = world.create(root)
    own = MatG::Material3D.new(tint: Garnet::Color::WHITE)
    model << MatC::Drawables3D.new([MatG::Draw3D.new(triangle, material: own), MatG::Draw3D.new(triangle, material: own),
                                    MatG::Draw3D.new(triangle, material: own)])
    model << MatC::MaterialRef3D.new("wood", slots: ["", "brass"])
    target = MatG::RenderTarget.new(40, 40)

    # Unknown materials keep each draw's own.
    scene.extract_3d(root, camera, target).draws.map(&.material.tint).uniq!.should eq([Garnet::Color::WHITE])

    wood = Garnet::Color.new(0.5_f32, 0.3_f32, 0.1_f32, 1_f32)
    brass = Garnet::Color.new(0.9_f32, 0.7_f32, 0.2_f32, 1_f32)
    library["wood"] = MatG::Material3D.new(tint: wood, double_sided: false)
    library["brass"] = MatG::Material3D.new(tint: brass)
    tints = scene.extract_3d(root, camera, target).draws.map(&.material.tint)
    tints.should eq([wood, brass, wood])

    revision = library.revision
    library["wood"] = MatG::Material3D.new(tint: brass)
    library.revision.should be > revision
    scene.extract_3d(root, camera, target).draws.first.material.tint.should eq(brass)
    library.delete("wood")
    scene.extract_3d(root, camera, target).draws.first.material.tint.should eq(Garnet::Color::WHITE)
  end

  it "keeps a draw's own texture when the shared material has none" do
    texture = MatG::Texture.new(MatG::Image.new(1, 1, Bytes[255, 0, 0, 255]))
    textured = MatG::Material3D.new(tint: Garnet::Color::WHITE, texture: texture)
    shared = MatG::Material3D.new(tint: Garnet::Color.new(0.2_f32, 0.2_f32, 0.2_f32, 1_f32), alpha: :cutout, double_sided: false)
    merged = Garnet::Scene::MaterialLibrary3D.merge(shared, textured)
    merged.texture.should eq(texture)
    merged.tint.should eq(shared.tint)
    merged.alpha.should eq(MatG::Alpha3D::Cutout)
    merged.double_sided?.should be_false

    own_texture = MatG::Material3D.new(tint: Garnet::Color::WHITE, texture: MatG::Texture.new(MatG::Image.new(1, 1, Bytes[0, 0, 255, 255])))
    Garnet::Scene::MaterialLibrary3D.merge(own_texture, textured).texture.should eq(own_texture.texture)
  end

  it "keeps a draw's program when the shared material has none" do
    stylized = MatG::Material3D.new.with_program(MatG::Materials3D::STYLIZED_LIT_PROGRAM)
    plain = MatG::Material3D.new(tint: Garnet::Color.new(0.4_f32, 0.4_f32, 0.4_f32, 1_f32))
    merged = Garnet::Scene::MaterialLibrary3D.merge(plain, stylized)
    merged.program.should eq(MatG::Materials3D::STYLIZED_LIT_PROGRAM)
    merged.tint.should eq(plain.tint)
    glow = MatG::Material3D.new.with_program(MatG::Materials3D::LIGHT_SHAFT_PROGRAM)
    Garnet::Scene::MaterialLibrary3D.merge(glow, stylized).program.should eq(MatG::Materials3D::LIGHT_SHAFT_PROGRAM)
  end

  it "keeps the two shader stages and their parameter block together when merging textures" do
    vertex = MatG::Vertex3D.new(MatG::Shaders::Mesh3D::MESH3D_VERTEX, MatG::Shaders::StylizedLit::StylizedLitParameters)
    block = MatG::Shaders::StylizedLit::StylizedLitParameters.new
    block.specular_strength = 0.5_f32
    displaced = MatG::Material3D.new(vertex: vertex, parameters: MatG::ShaderParameters.new(block))
    textured = MatG::Material3D.new(texture: MatG::Drawing.white)
    library = Garnet::Scene::MaterialLibrary3D
    [library.merge(displaced, textured), library.merge(textured, displaced)].each do |combined|
      combined.vertex.should be(vertex)
      combined.parameters.should eq(displaced.parameters)
      combined.texture.should eq(textured.texture)
    end
    fragment = MatG::Material3D.new(program: MatG::Materials3D::LIGHT_SHAFT_PROGRAM)
    library.merge(displaced, fragment).program.should be_nil
    library.merge(fragment, displaced).vertex.should be_nil
  end

  it "keeps a draw's UV set with its texture and an instance's lightmap" do
    texture = MatG::Texture.new(MatG::Image.new(1, 1, Bytes[255, 0, 0, 255]))
    baked = MatG::Lightmap3D.new(MatG::LightmapResult.new(1, 1, [1_f32, 1_f32, 1_f32], [true]).to_texture, scale_offset: {0.5, 0.5, 0, 0})
    draw = MatG::Material3D.new(texture: texture, uv_set: 2).with_lightmap(baked)
    plain = MatG::Material3D.new(tint: Garnet::Color.new(0.3_f32, 0.3_f32, 0.3_f32, 1_f32))
    merged = Garnet::Scene::MaterialLibrary3D.merge(plain, draw)
    merged.uv_set.should eq(2)
    merged.lightmap.should eq(baked)

    own = MatG::Material3D.new(texture: texture, uv_set: 1)
    merged = Garnet::Scene::MaterialLibrary3D.merge(own, draw)
    merged.uv_set.should eq(1)
    merged.lightmap.should eq(baked)
    Garnet::Scene::MaterialLibrary3D.merge(own, MatG::Material3D.new).should eq(own)

    other = MatG::Lightmap3D.new(baked.texture, scale_offset: {0.25, 0.25, 0.5, 0.5})
    Garnet::Scene::MaterialLibrary3D.merge(own.with_lightmap(other), draw).lightmap.should eq(other)
  end
end

describe Garnet::Scene::Components::Lightmapped3D do
  it "lights an entity's draws with baked lightmaps on top of their materials" do
    scene = Garnet::Scene.new
    world = Garnet::World.new
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    root = world.create
    camera = world.create(root)
    camera << MatC::Transform3D.new(position: MatM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << MatC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    mesh = MatG::LightmapUV.generate(triangle)
    atlas = MatG::LightmapResult.new(2, 2, Array.new(12, 1_f32), Array.new(4, true)).to_texture
    first = MatG::Lightmap3D.new(atlas, scale_offset: {0.5, 0.5, 0, 0})
    second = MatG::Lightmap3D.new(atlas, scale_offset: {0.5, 0.5, 0.5, 0})
    model = world.create(root)
    own = MatG::Material3D.new
    model << MatC::Drawables3D.new([MatG::Draw3D.new(mesh, material: own), MatG::Draw3D.new(mesh, material: own)])
    model << MatC::Lightmapped3D.new(first, slots: [nil, second] of MatG::Lightmap3D?)
    model << MatC::MaterialRef3D.new("wood")
    library["wood"] = MatG::Material3D.new(tint: Garnet::Color.new(0.5_f32, 0.3_f32, 0.1_f32, 1_f32))
    target = MatG::RenderTarget.new(40, 40)

    draws = scene.extract_3d(root, camera, target).draws
    draws.map(&.material.lightmap).should eq([first, second])
    draws.map(&.material.tint).uniq!.should eq([Garnet::Color.new(0.5_f32, 0.3_f32, 0.1_f32, 1_f32)])

    single = world.create(root)
    single << MatC::MeshDrawable3D.new(mesh, own)
    single << MatC::Lightmapped3D.new(second)
    scene.extract_3d(root, camera, target).draws.last.material.lightmap.should eq(second)
    MatC::Lightmapped3D.new.lightmap_for(0).should be_nil
  end
end

private struct TerrainTestParameters
  SIZE   = 32
  FIELDS = [
    MatG::ShaderField.new("grain", "float", 0),
    MatG::ShaderField.new("mgTerrainState", "float4", 16),
  ]
end

describe "Terrain material graph inputs" do
  it "binds the prepared splat independently of the atlas and keeps unrelated graph maps and values" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Terrain3DPlugin.new)
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    scene = Garnet::Scene.new
    root = world.create
    camera = world.create(root)
    camera << MatC::Transform3D.new(position: MatM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << MatC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    tile = world.create(root)
    tile << MatC::Transform3D.new
    tile << MatC::MaterialRef3D.new("grass")
    paint = MatG::Texture.new(MatG::Image.new(1, 1, Bytes[0, 255, 0, 255], color_space: MatG::ColorSpace::Linear))
    atlas = MatG::Texture.new(MatG::Image.new(1, 1, Bytes[100, 150, 200, 255]))
    tile << MatC::Terrain3D.new(width: 4_f32, depth: 4_f32, columns: 2, rows: 2, splat_texture: paint,
      cliff_slope: 0.32_f32, tile_scale: 2_f32, water_y: -4_f32)
    program = MatG::Fragment3D.new(MatG::Shaders::ProjectedDecal::PROJECTED_DECAL_FRAGMENT, TerrainTestParameters)
    grain, state = program.parameter_fields
    params = MatG::ShaderParameters.zeroed(32).with(grain, [0.6_f32])
    maps = MatG::ShaderMaps3D.new(slot3: MatG::MaterialMap3D.new(atlas))
    library["grass"] = MatG::Material3D.new(texture: atlas, program: program, parameters: params,
      physical: MatG::PhysicalMaterial3D.new(shader_maps: maps))
    target = MatG::RenderTarget.new(40, 40)
    extract = -> {
      world.frame(0.016_f32)
      scene.extract_3d(root, camera, target).draws.first.material
    }
    result = extract.call
    result.parameters.should_not(be_nil).values(state).should eq([2_f32, 0.32_f32, -4_f32, 3_f32])
    result.parameters.should_not(be_nil).values(grain).should eq([0.6_f32])
    result.physical.should_not(be_nil).occlusion_map.should_not(be_nil).texture.should eq(paint)
    result.physical.should_not(be_nil).shader_maps.should_not(be_nil).slot3.should eq(maps.slot3)
    result.texture.should eq(atlas)
    params.values(state).should eq([0_f32] * 4)
    tile << MatC::Terrain3D.new(width: 4_f32, depth: 4_f32, atlas_texture: atlas)
    generated = extract.call
    generated.physical.should_not(be_nil).occlusion_map.should_not(be_nil).texture.should_not eq(paint)
    generated.parameters.should_not(be_nil).values(state).last.should eq(1_f32)
    tile << MatC::Terrain3D.new(width: 4_f32, depth: 4_f32)
    bare = extract.call
    bare.physical.should_not(be_nil).occlusion_map.should be_nil
    bare.parameters.should_not(be_nil).values(state).last.should eq(0_f32)
    library.delete("grass")
    extract.call.program.should be_nil
  end
end

private struct ParticleTestParameters
  SIZE   = 32
  FIELDS = [
    MatG::ShaderField.new("radius", "float", 0),
    MatG::ShaderField.new("mgParticleState", "float4", 16),
  ]
end

describe "Particle material graph inputs" do
  it "samples each live particle independently without mutating the shared instance" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Particles3DPlugin.new)
    library = world.resource(Garnet::Scene::MaterialLibrary3D) { Garnet::Scene::MaterialLibrary3D.new }
    root = world.create
    camera = world.create(root)
    camera << MatC::Transform3D.new(position: MatM::Vec3.new(0_f32, 0_f32, 6_f32))
    camera << MatC::Camera3D.orthographic(8_f32, near: 1_f32, far: 12_f32)
    emitter = world.create(root)
    emitter << MatC::ParticleEmitter3D.new(kind: MatC::ParticleEmitter3D::Kind::Smoke, count: 2,
      intensity: 2_f32, tint: Garnet::Color.new(0.5, 1, 1, 0.5))
    emitter << MatC::MaterialRef3D.new("mist")
    program = MatG::Fragment3D.new(MatG::Shaders::FireParticle::FIRE_PARTICLE_FRAGMENT, ParticleTestParameters)
    radius, state = program.parameter_fields
    params = MatG::ShaderParameters.zeroed(32).with(radius, [0.45_f32])
    library["mist"] = MatG::Material3D.new(tint: Garnet::Color.new(1, 0.5, 1, 0.5), alpha: :blend,
      double_sided: true, casts_shadow: false, program: program, parameters: params)
    scene = Garnet::Scene.new
    extract = -> {
      world.frame(0.1_f32)
      scene.extract_3d(root, camera, MatG::RenderTarget.new(40, 40)).draws.map(&.material)
    }
    draws = extract.call
    draws.size.should eq(2)
    states = draws.map do |material|
      material.tint.should eq(Garnet::Color.new(0.5, 0.5, 1, 0.25))
      material.depth_write?.should be_false
      material.parameters.should_not(be_nil).values(radius).should eq([0.45_f32])
      material.parameters.should_not(be_nil).values(state)
    end
    states.map(&.[0]).sort_by!(&.as(Float32)).should eq([0.075_f32, 0.585_f32])
    states.map(&.[1]).uniq!.size.should eq(2)
    states.each(&.[2..].should(eq([2_f32, 3_f32])))
    extract.call.first.parameters.should_not(be_nil).values(state).should_not eq(states.first)
    params.values(state).should eq([0_f32] * 4)
    library.delete("mist")
    extract.call.first.program.should eq(MatG::Materials3D::FIRE_PARTICLE_PROGRAM)
  ensure
    world.try &.close
  end
end
