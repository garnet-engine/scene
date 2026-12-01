require "spec"
require "../src/garnet-scene"

describe "Phase 1 3D pipeline, materials, and post-processing" do
  it "supports Alpha3D::Additive, depth_write, receives_planar_reflection, and Environment3D scene uniforms" do
    Garnet::Graphics::Alpha3D::Opaque.translucent?.should be_false
    Garnet::Graphics::Alpha3D::Cutout.translucent?.should be_false
    Garnet::Graphics::Alpha3D::Blend.translucent?.should be_true
    Garnet::Graphics::Alpha3D::Additive.translucent?.should be_true

    additive = Garnet::Graphics::Material3D.new(alpha: :additive, reads_scene_depth: true)
    additive.depth_write?.should be_false
    additive.reads_scene_depth?.should be_true

    custom_depth = Garnet::Graphics::Material3D.new(alpha: :opaque, depth_write: false, receives_planar_reflection: true)
    custom_depth.depth_write?.should be_false
    custom_depth.receives_planar_reflection?.should be_true

    env = Garnet::Graphics::Environment3D.new(
      time: 4.5_f32,
      wind_direction: Garnet::Math::Vec3.new(0.8_f32, 0_f32, 0.6_f32),
      wind_strength: 1.25_f32,
      interactor: Garnet::Math::Vec3.new(10_f32, 2_f32, -5_f32),
      interactor_radius: 1.8_f32
    )
    su = env.scene_uniforms
    su[0].should eq(4.5_f32)
    su[1].should eq(0.8_f32)
    su[2].should eq(0.6_f32)
    su[3].should eq(1.25_f32)
    su[4].should eq(10_f32)
    su[5].should eq(2_f32)
    su[6].should eq(-5_f32)
    su[7].should eq(1.8_f32)
  end

  it "wires PlanarReflection3D, Environment3D scene uniforms, and Sprite3DStyle through Scene#extract_3d" do
    world = Garnet::World.new
    root = Garnet::Entity.new
    root << Garnet::Scene::Components::Scene3DRoot.new
    root << Garnet::Scene::Components::Environment3D.new(
      Garnet::Graphics::Environment3D.new(time: 2.0_f32, wind_strength: 0.7_f32, interactor: Garnet::Math::Vec3.new(1_f32, 0_f32, 2_f32), interactor_radius: 1.5_f32)
    )
    root << Garnet::Scene::Components::PlanarReflection3D.new(Garnet::Graphics::ClipPlane3D.new(Garnet::Math::Vec3.new(0_f32, 1_f32, 0_f32), 0_f32), width: 256, height: 144)

    light = Garnet::Entity.new
    light << Garnet::Scene::Components::Light3D.new(Garnet::Graphics::Light3D.directional(Garnet::Math::Vec3.new(0.4_f32, 0.8_f32, 0.4_f32)))
    root << light

    sprite_ent = Garnet::Entity.new
    sprite_ent << Garnet::Scene::Components::Transform3D.new(0_f32, 1_f32, 0_f32)
    sprite_ent << Garnet::Graphics::Components::Sprite.new(Garnet::Graphics::TextureRegion.new(Garnet::Graphics::Drawing.white), 2_f32, 3_f32)
    sprite_ent << Garnet::Scene::Components::Sprite3DStyle.new(
      lit: true, alpha: :cutout, cutoff: 0.45_f32, casts_shadow: true,
      program: Garnet::Graphics::Materials3D::LIT_SPRITE_PROGRAM, tilt_x: -0.15_f32
    )
    root << sprite_ent

    cam = Garnet::Entity.new
    cam << Garnet::Scene::Components::Transform3D.new(0_f32, 3_f32, 8_f32)
    cam << Garnet::Scene::Components::Camera3D.perspective(1.0_f32, 0.1_f32, 100_f32)
    root << cam

    world.adopt(root)
    scene = Garnet::Scene.new
    frame = scene.extract_3d(root, cam, Garnet::Graphics::RenderTarget.new(320, 180))

    frame.planar_reflection.should_not be_nil
    frame.planar_reflection.not_nil!.width.should eq(256)
    frame.environment.time.should eq(2.0_f32)
    frame.environment.wind_strength.should eq(0.7_f32)
    frame.environment.interactor_radius.should eq(1.5_f32)
    frame.environment.lights.size.should eq(1)

    frame.size.should eq(1)
    mat = frame[0].material
    mat.unlit?.should be_false
    mat.alpha.should eq(Garnet::Graphics::Alpha3D::Cutout)
    mat.casts_shadow?.should be_true
    mat.program.should eq(Garnet::Graphics::Materials3D::LIT_SPRITE_PROGRAM)
  ensure
    world.try &.close
  end

  it "submits PostProcess3D (Bloom, DoF, ToneMap, Vignette, ColorLUT, Antialias) via Scene::Plugin" do
    world = Garnet::World.new
    world.add_plugin(Garnet::Scene::Plugin.new)
    world.resource(Garnet::Scene::Screen).resize(640_f32, 360_f32)

    root = Garnet::Entity.new
    root << Garnet::Scene::Components::Scene3DRoot.new
    mesh_ent = Garnet::Entity.new
    mesh_ent << Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::PLANE)
    root << mesh_ent

    lut_tex = Garnet::Graphics::Texture.new(Garnet::Graphics::ColorLUT.identity_image(8))
    cam = Garnet::Entity.new
    cam << Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 5_f32)
    cam << Garnet::Scene::Components::Camera3D.perspective(1.0_f32, 0.1_f32, 100_f32)
    cam << Garnet::Scene::Components::ScreenCamera3D.new
    cam << Garnet::Scene::Components::PostProcess3D.new(
      bloom: Garnet::Graphics::Bloom.new(intensity: 0.4_f32),
      depth_of_field: Garnet::Scene::Components::DepthOfFieldConfig.new(focus_distance: 5_f32),
      tone_map: Garnet::Graphics::ToneMap.new(exposure: 1.1_f32, mode: :aces),
      vignette: Garnet::Graphics::Vignette.new(intensity: 0.2_f32, roundness: 0.5_f32),
      color_lut: Garnet::Graphics::ColorLUT.new(lut_tex, 0.8_f32),
      antialias: Garnet::Graphics::Antialias.new
    )
    root << cam
    world.adopt(root)

    world.frame(1_f32 / 60_f32)
    queue = world.resource(Garnet::Scene::RenderQueue)
    drawing = queue.compose
    effects_op = drawing.find(&.is_a?(Garnet::Graphics::EffectsOp)).as(Garnet::Graphics::EffectsOp)
    chain = effects_op.chain.effects
    chain.map(&.class).should eq([
      Garnet::Graphics::Bloom,
      Garnet::Graphics::DepthOfField3D,
      Garnet::Graphics::ToneMap,
      Garnet::Graphics::Vignette,
      Garnet::Graphics::ColorLUT,
      Garnet::Graphics::Antialias,
    ])
    chain[2].as(Garnet::Graphics::ToneMap).mode.should eq(Garnet::Graphics::ToneMap::Mode::ACES)
  ensure
    world.try &.close
  end

  it "constructs all built-in Materials3D presets cleanly" do
    tex = Garnet::Graphics::Drawing.white
    lin = Garnet::Graphics::Texture.new(Garnet::Graphics::Image.new(4, 4, Bytes.new(64, 128_u8), color_space: :linear))
    m1 = Garnet::Graphics::Materials3D.stylized_lit(tex, normal_height_map: lin, pom_depth: 0.04_f32, water_y: -0.3_f32)
    m1.program.should eq(Garnet::Graphics::Materials3D::STYLIZED_LIT_PROGRAM)

    m2 = Garnet::Graphics::Materials3D.lit_sprite(tex)
    m2.alpha.should eq(Garnet::Graphics::Alpha3D::Cutout)

    m3 = Garnet::Graphics::Materials3D.terrain_splat(tex, lin)
    m3.program.should eq(Garnet::Graphics::Materials3D::TERRAIN_SPLAT_PROGRAM)

    m4 = Garnet::Graphics::Materials3D.stylized_water
    m4.receives_planar_reflection?.should be_true
    m4.reads_scene_depth?.should be_true

    m5 = Garnet::Graphics::Materials3D.foliage_wind(tex, :grass)
    m5.program.should eq(Garnet::Graphics::Materials3D::FOLIAGE_WIND_PROGRAM)

    m6 = Garnet::Graphics::Materials3D.fire_particle(:flame)
    m6.alpha.should eq(Garnet::Graphics::Alpha3D::Additive)
    m6.depth_write?.should be_false

    m7 = Garnet::Graphics::Materials3D.light_shaft
    m7.alpha.should eq(Garnet::Graphics::Alpha3D::Additive)
    m7.depth_write?.should be_false
  end
end

describe Garnet::Scene::Components::ShaderMaterial3D do
  it "draws the entity's meshes and model draws with its program and parameters" do
    world = Garnet::World.new
    root = Garnet::Entity.new
    root << Garnet::Scene::Components::Scene3DRoot.new
    program = Garnet::Graphics::Materials3D::FIRE_PARTICLE_PROGRAM
    flame = Garnet::Graphics::Materials3D.fire_particle(:ember, intensity: 2_f32).parameters
    tint = Garnet::Color.new(0.2_f32, 0.4_f32, 0.6_f32, 1_f32)
    mesh = Garnet::Entity.new
    mesh << Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 0_f32)
    mesh << Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::PLANE, Garnet::Graphics::Material3D.new(tint: tint))
    mesh << Garnet::Scene::Components::ShaderMaterial3D.new(program, flame)
    root << mesh
    model = Garnet::Entity.new
    model << Garnet::Scene::Components::Transform3D.new(1_f32, 0_f32, 0_f32)
    model << Garnet::Scene::Components::Drawables3D.new([Garnet::Graphics::Draw3D.new(Garnet::Graphics::Mesh3D::PLANE)])
    model << Garnet::Scene::Components::ShaderMaterial3D.new(program)
    root << model
    plain = Garnet::Entity.new
    plain << Garnet::Scene::Components::Transform3D.new(-1_f32, 0_f32, 0_f32)
    plain << Garnet::Scene::Components::MeshDrawable3D.new(Garnet::Graphics::Mesh3D::PLANE)
    root << plain
    cam = Garnet::Entity.new
    cam << Garnet::Scene::Components::Transform3D.new(0_f32, 0_f32, 6_f32)
    cam << Garnet::Scene::Components::Camera3D.perspective(1.0_f32, 0.1_f32, 100_f32)
    root << cam
    world.adopt(root)

    frame = Garnet::Scene.new.extract_3d(root, cam, Garnet::Graphics::RenderTarget.new(64, 64))
    materials = frame.draws.map(&.material)
    shaded = materials.select(&.program.same?(program))
    shaded.size.should eq(2)
    shaded.map(&.parameters).should contain(flame)
    shaded.map(&.parameters).should contain(program.default_parameters)
    shaded.find! { |material| material.parameters == flame }.tint.should eq(tint)
    materials.count { |material| material.program.nil? }.should eq(1)
  end
end
