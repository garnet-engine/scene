require "spec"
require "../src/garnet-scene"

private alias S = Garnet::Scene::Components
private alias G = Garnet::Graphics
private alias M = Garnet::Math

private def high_poly_grid(cells : Int32 = 16) : G::Mesh3D
  positions = [] of Float32
  uvs = [] of Float32
  normals = [] of Float32
  tangents = [] of Float32
  indices = [] of UInt32
  stride = cells + 1
  stride.times do |row|
    stride.times do |col|
      x = (col.to_f32 / cells - 0.5_f32) * 2.0_f32
      z = (row.to_f32 / cells - 0.5_f32) * 2.0_f32
      y = ::Math.sin(x * 2.0).to_f32 * 0.25_f32
      positions << x << y << z
      uvs << (col.to_f32 / cells) << (row.to_f32 / cells)
      normals << 0_f32 << 1_f32 << 0_f32
      tangents << 1_f32 << 0_f32 << 0_f32 << 1_f32
    end
  end
  cells.times do |row|
    cells.times do |col|
      a = (row * stride + col).to_u32
      b = a + 1_u32
      c = a + stride.to_u32
      d = c + 1_u32
      indices << a << c << b << b << c << d
    end
  end
  G::Mesh3D.new(
    G::Stream(Float32).new(positions),
    G::Stream(UInt32).new(indices),
    uvs: G::Stream(Float32).new(uvs),
    normals: G::Stream(Float32).new(normals),
    tangents: G::Stream(Float32).new(tangents),
  )
end

describe "Garnet::Scene automatic LOD chains and distant-object crushing" do
  it "automatically simplifies high-poly Drawables3D, selects tiers by screen size, biases distant mipmaps, and culls tiny objects" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn
    camera = world.spawn(
      S::Camera3D.perspective(1.0_f32, near: 0.1_f32, far: 500_f32),
      S::Transform3D.look_at(M::Vec3.new(0_f32, 1_f32, 4_f32), M::Vec3.zero),
    )
    target = G::RenderTarget.new(1280, 720)

    hi_mesh = high_poly_grid(16) # 512 tris
    tex = G::Texture.new(G::Image.new(4, 4, Bytes.new(4 * 4 * 4, 255_u8)), mipmaps: true)
    mat = G::Material3D.new(
      texture: tex,
      sampler: G::Sampler3D.trilinear(G::Wrap3D::Repeat, G::Wrap3D::Repeat),
      physical: G::PhysicalMaterial3D.new(metallic: 0.2_f32, roughness: 0.7_f32),
    )

    config = Garnet::Scene::AutoLODConfig3D.new(
      ratios: [1.0_f32, 0.5_f32, 0.2_f32, 0.08_f32],
      screen_fractions: [0.35_f32, 0.15_f32, 0.05_f32, 0.0_f32],
      min_triangles: 100,
      hysteresis: 0.01_f32,
      cull_fraction: 0.015_f32,
      distant_mip_bias: 1.0_f32,
    )
    drawables = S::Drawables3D.auto_lod([G::Draw3D.new(hi_mesh, material: mat)], config)
    drawables.has_lods?.should be_true
    drawables.lod_count.should eq(4)
    # #each / #size always expose LOD0 for tools and inspectors
    drawables.size.should eq(1)
    lod0_tris = 0
    drawables.each { |draw| lod0_tris = draw.mesh.indices.size // 3 }
    lod0_tris.should eq(512)

    prop = world.spawn(drawables, S::Transform3D.new(0_f32, 0_f32, 0_f32))
    root << prop

    # Close up: LOD0 (full 512 tris, lod_bias == 0)
    near_frame = scene.extract_3d(root, camera, target)
    near_frame.draws.size.should eq(1)
    (near_frame.draws[0].mesh.indices.size // 3).should eq(512)
    near_frame.draws[0].material.sampler.lod_bias.should eq(0_f32)

    # Medium distance: coarser LOD1/LOD2
    prop << S::Transform3D.new(0_f32, 0_f32, -16_f32)
    mid_frame = scene.extract_3d(root, camera, target)
    mid_frame.draws.size.should eq(1)
    mid_tris = mid_frame.draws[0].mesh.indices.size // 3
    mid_tris.should be < 512

    # Far distance: aggressive silhouette crush (LOD3) + positive mipmap LOD bias
    prop << S::Transform3D.new(0_f32, 0_f32, -65_f32)
    far_frame = scene.extract_3d(root, camera, target)
    far_frame.draws.size.should eq(1)
    far_tris = far_frame.draws[0].mesh.indices.size // 3
    far_tris.should be < mid_tris
    far_frame.draws[0].material.sampler.lod_bias.should be > 0_f32

    # Very far (tiny sub-threshold on screen): completely culled!
    prop << S::Transform3D.new(0_f32, 0_f32, -400_f32)
    culled_frame = scene.extract_3d(root, camera, target)
    culled_frame.draws.should be_empty
  end

  it "uses coarser shadow-caster LODs and culls tiny distant shadow casters" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn(
      S::CascadedShadow3D.new(max_distance: 200_f32),
      S::Environment3D.new(G::Environment3D.new(lights: [G::Light3D.directional(M::Vec3.new(0.4_f32, 0.9_f32, 0.3_f32))])),
    )
    camera = world.spawn(
      S::Camera3D.perspective(1.0_f32, near: 0.1_f32, far: 400_f32),
      S::Transform3D.look_at(M::Vec3.new(0_f32, 1_f32, 4_f32), M::Vec3.zero),
    )
    target = G::RenderTarget.new(1280, 720)

    hi_mesh = high_poly_grid(16)
    config = Garnet::Scene::AutoLODConfig3D.new(
      ratios: [1.0_f32, 0.45_f32, 0.15_f32],
      screen_fractions: [0.30_f32, 0.10_f32, 0.0_f32],
      min_triangles: 100,
      shadow_lod_bias: 1,
      shadow_cull_fraction: 0.04_f32,
      cull_fraction: 0.005_f32,
    )
    prop = world.spawn(S::Drawables3D.auto_lod([G::Draw3D.new(hi_mesh)], config), S::Transform3D.new(0_f32, 0_f32, 0_f32))
    root << prop

    # Up close: main view gets LOD0 (512 tris), shadow pass gets LOD1 (< 512 tris)!
    frame = scene.extract_3d(root, camera, target)
    (frame.draws[0].mesh.indices.size // 3).should eq(512)
    shadow = frame.shadow || fail "missing shadow"
    shadow_draws = shadow.frames.first.draws
    shadow_draws.size.should eq(1)
    (shadow_draws[0].mesh.indices.size // 3).should be < 512

    # Far away (visible in main pass, but below shadow_cull_fraction): skips shadow casting!
    prop << S::Transform3D.new(0_f32, 0_f32, -90_f32)
    far_frame = scene.extract_3d(root, camera, target)
    far_frame.draws.size.should eq(1)
    far_shadow = far_frame.shadow || fail "missing far shadow"
    far_shadow.frames.all?(&.draws.empty?).should be_true
  end

  it "applies scene-root LODSettings3D quality presets globally" do
    world = Garnet::World.new
    scene = Garnet::Scene.new
    root = world.spawn(S::LODSettings3D.low) # min_lod: 1
    camera = world.spawn(
      S::Camera3D.perspective(1.0_f32, near: 0.1_f32, far: 200_f32),
      S::Transform3D.look_at(M::Vec3.new(0_f32, 1_f32, 3_f32), M::Vec3.zero),
    )
    target = G::RenderTarget.new(1280, 720)

    hi_mesh = high_poly_grid(16)
    group = S::LODGroup3D.auto(hi_mesh, config: Garnet::Scene::AutoLODConfig3D.new(
      ratios: [1.0_f32, 0.4_f32, 0.15_f32],
      min_triangles: 100,
    ))
    prop = world.spawn(group, S::Transform3D.new(0_f32, 0_f32, 0_f32))
    root << prop

    # Even right in front of the camera, LODSettings3D.low skips LOD0 (min_lod == 1)
    frame = scene.extract_3d(root, camera, target)
    frame.draws.size.should eq(1)
    (frame.draws[0].mesh.indices.size // 3).should be < 512
  end

  it "generates automatic LODs in Model3DLoaderPlugin and accepts pre-cooked LODLoader tiers" do
    hi_mesh = high_poly_grid(16)
    low_mesh = G::Mesh3D::UNIT_BOX

    world = Garnet::World.new
    loader = ->(id : String) : Array(G::Draw3D)? {
      id == "hero.glb" ? [G::Draw3D.new(hi_mesh)] : nil
    }
    lod_loader = ->(id : String) : Array(S::LODDrawablesLevel3D)? {
      if id == "cooked.glb"
        [
          S::LODDrawablesLevel3D.new([G::Draw3D.new(hi_mesh)], 0.3_f32, 0_f32),
          S::LODDrawablesLevel3D.new([G::Draw3D.new(low_mesh)], 0.0_f32, 0.5_f32),
        ]
      end
    }
    world.add_plugin(Garnet::Scene::Model3DLoaderPlugin.new(
      loader,
      stylized: false,
      lod_loader: lod_loader,
      auto_lod: true,
      lod_config: Garnet::Scene::AutoLODConfig3D.new(ratios: [1.0_f32, 0.4_f32], min_triangles: 100),
    ))

    hero = world.spawn(S::Model3D.new("hero.glb", scale: 2.0_f32, casts_shadow: false))
    cooked = world.spawn(S::Model3D.new("cooked.glb"))

    deadline = Time.instant + 5.seconds
    until hero.has_component?(S::Drawables3D) && cooked.has_component?(S::Drawables3D)
      raise "Timed out waiting for Model3DLoaderPlugin background LOD build" if Time.instant > deadline
      world.frame(1_f32 / 60_f32)
      sleep 5.milliseconds
    end

    hero_d = hero[S::Drawables3D]
    hero_d.has_lods?.should be_true
    hero_d.lod_count.should eq(2)
    hero_d.each(&.material.casts_shadow?.should(be_false))

    cooked_d = cooked[S::Drawables3D]
    cooked_d.has_lods?.should be_true
    cooked_d.lod_count.should eq(2)
    cooked_levels = cooked_d.lod_levels || fail "missing cooked lod levels"
    cooked_levels[1].draws[0].mesh.should eq(low_mesh)
  end
end
