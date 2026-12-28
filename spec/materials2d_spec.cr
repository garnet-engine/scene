require "spec"
require "../src/garnet-scene"

private alias CanvasScene = Garnet::Scene
private alias CanvasG = Garnet::Graphics
private alias CanvasS = Garnet::Scene::Components

private def canvas_effect(name)
  CanvasG::CanvasShaderPass.new(CanvasG::Fragment2D.custom(name))
end

describe Garnet::Scene::MaterialLibrary2D do
  it "keeps sprite placement, atlas frame and tint when swapping a live material" do
    world = Garnet::World.new
    scene = CanvasScene.new
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    atlas = CanvasG::Texture.new(CanvasG::Image.new(2, 1, Bytes.new(8, 255_u8)))
    frame = CanvasG::TextureRegion.new(atlas, width: 1)
    sprite = CanvasG::Components::Sprite.new(frame, 12, 8, anchor_x: 0.5, tint: Garnet::Color.new(1, 0.5, 1, 0.5), flip_x: true)
    entity = world.spawn(sprite, CanvasS::MaterialRef2D.new("hero"))
    extract = -> { scene.extract(entity)[0].as(CanvasG::PrimitiveOp) }
    extract.call.primitive.should be(sprite.primitive)
    pass = canvas_effect("fire")
    library["hero"] = CanvasScene::Material2D.new(pass, tint: Garnet::Color.new(0.25, 1, 1, 0.5), blend: :additive)
    op = extract.call
    op.transform.should eq(sprite.placement(Garnet::Math::Mat4.identity))
    op.primitive.each_draw do |draw|
      draw.material.tint.should eq(Garnet::Color.new(0.25, 0.5, 1, 0.25))
      draw.material.effect.should be(pass)
      draw.material.region.should eq(frame)
      draw.blend.additive?.should be_true
    end
    next_frame = CanvasG::TextureRegion.new(atlas, x: 1, width: 1)
    entity.mut(CanvasG::Components::Sprite).region = next_frame
    library["hero"] = CanvasScene::Material2D.new(canvas_effect("ice"))
    extract.call.primitive.each_draw do |draw|
      draw.material.region.should eq(next_frame)
      draw.material.effect.as(CanvasG::CanvasShaderPass).fragment.name.should eq("ice")
      draw.blend.source_over?.should be_true
    end
    library.delete("hero")
    extract.call.primitive.should be(entity[CanvasG::Components::Sprite].primitive)
  end

  it "appends a post pass after existing effects on exactly the referenced subtree" do
    world = Garnet::World.new
    scene = CanvasScene.new
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    pass = canvas_effect("grade")
    library["grade"] = CanvasScene::Material2D.new(pass)
    sprite = CanvasG::Components::Sprite.new(CanvasG::TextureRegion.new(CanvasG::Drawing.white))
    root = world.spawn
    before = canvas_effect("wave")
    chain = CanvasG::EffectChain.new([before] of CanvasG::ImageEffect)
    group = world.spawn(CanvasS::PostProcessRef2D.new("grade"), CanvasG::Components::Effects.new(chain), parent: root)
    world.spawn(sprite, parent: group)
    world.spawn(sprite, parent: root)
    drawing = scene.extract(root)
    drawing.size.should eq(2)
    effects = drawing[0].as(CanvasG::EffectsOp)
    effects.content.size.should eq(1)
    effects.chain.effects.should eq([before, pass])
    chain.effects.should eq([before])
    drawing[1].should be_a(CanvasG::PrimitiveOp)
    library.delete("grade")
    scene.extract(root)[0].as(CanvasG::EffectsOp).chain.should be(chain)
  end

  it "samples a shared animated material once per simulation time, respecting pause" do
    world = Garnet::World.new
    world.add_plugin(CanvasScene::Plugin.new)
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    samples = [] of Float32
    library.animate("shared") do |time|
      samples << time
      CanvasScene::Material2D.new(canvas_effect("flash"))
    end
    sprite = CanvasG::Components::Sprite.new(CanvasG::TextureRegion.new(CanvasG::Drawing.white))
    2.times { world.spawn(sprite, CanvasS::MaterialRef2D.new("shared")) }
    world.frame(0.125_f32)
    world.time_scale.scale = 0
    world.frame(1_f32)
    world.time_scale.scale = 0.5
    world.frame(0.25_f32)
    samples.should eq([0.125_f32, 0.25_f32])
    library["shared"] = CanvasScene::Material2D.new(canvas_effect("still"))
    world.frame(0.5_f32)
    samples.size.should eq(2)
  end
end

describe CanvasS::PostProcessRef3D do
  it "filters the combined screen and preview once, independently of native lens effects" do
    world = Garnet::World.new
    plugin = CanvasScene::Plugin.new
    world.add_plugin(plugin)
    world.resource(CanvasScene::Screen).resize(64_f32, 64_f32)
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    pass = canvas_effect("film")
    library["film"] = CanvasScene::Material2D.new(pass)
    2.times { world.spawn(CanvasS::Scene3DRoot.new) }
    camera = world.spawn(CanvasS::Camera3D.perspective(1_f32), CanvasS::ScreenCamera3D.new, CanvasS::PostProcessRef3D.new("film"))
    world.frame(1_f32 / 60_f32)
    preview = -> { plugin.extract_camera(world, camera, 64, 64) || fail "Missing camera preview" }
    [world.resource(CanvasScene::RenderQueue).compose, preview.call].each do |drawing|
      op = drawing.find(&.is_a?(CanvasG::EffectsOp)).as(CanvasG::EffectsOp)
      op.chain.effects.should eq([pass])
      op.content.size.should eq(2)
      op.content.all?(CanvasG::View3DOp).should be_true
    end
    world.resource(CanvasScene::RenderQueue).clear
    camera << CanvasS::ScreenCamera3D.new(viewport: {0.5, 0, 0.5, 1})
    world.frame(1_f32 / 60_f32)
    surface = world.resource(CanvasScene::RenderQueue).compose[0].as(CanvasG::SurfaceOp)
    surface.target.width.should eq(32)
    surface.target.height.should eq(64)
    surface.content[0].as(CanvasG::EffectsOp).chain.effects.should eq([pass])
    camera << CanvasS::PostProcessRef3D.new("film", enabled: false)
    preview.call.any?(CanvasG::EffectsOp).should be_false
    camera << CanvasS::PostProcessRef3D.new("film")
    library.delete("film")
    preview.call.any?(CanvasG::EffectsOp).should be_false
  ensure
    world.try &.close
  end

  it "runs after antialiasing on the selected camera and bypasses debug views" do
    world = Garnet::World.new
    scene = CanvasScene.new
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    pass = canvas_effect("film")
    library["film"] = CanvasScene::Material2D.new(pass)
    root = world.spawn(CanvasS::Scene3DRoot.new)
    aa = CanvasG::Antialias.new
    camera = world.spawn(CanvasS::Camera3D.perspective(1_f32), CanvasS::PostProcess3D.new(antialias: aa), CanvasS::PostProcessRef3D.new("film"))
    other = world.spawn(CanvasS::Camera3D.perspective(1_f32))
    rect = Garnet::Math::Rect.new(0_f32, 0_f32, 64_f32, 64_f32)
    target = CanvasG::RenderTarget.new(64, 64)
    draw = ->(cam : Garnet::Entity, debug : CanvasG::DebugView3D) do
      CanvasG::Drawing.record { |canvas| scene.draw_3d(canvas, root, cam, target, rect, debug_view: debug) }
    end
    draw.call(camera, CanvasG::DebugView3D::Lit)[0].as(CanvasG::EffectsOp).chain.effects.should eq([aa, pass])
    draw.call(camera, CanvasG::DebugView3D::Normals)[0].should be_a(CanvasG::View3DOp)
    draw.call(other, CanvasG::DebugView3D::Lit)[0].should be_a(CanvasG::View3DOp)
  ensure
    world.try &.close
  end
end

describe CanvasS::SkyMaterial3D do
  it "paints the sky once behind all roots and keeps camera inputs out of the shared pass" do
    world = Garnet::World.new
    plugin = CanvasScene::Plugin.new
    world.add_plugin(plugin)
    world.resource(CanvasScene::Screen).resize(80_f32, 40_f32)
    library = world.resource(CanvasScene::MaterialLibrary2D) { CanvasScene::MaterialLibrary2D.new }
    field = CanvasG::ShaderField.new("mgSkyBasis", "float4", 0, 3)
    program = CanvasG::Fragment2D.custom("sky", parameter_size: 64, parameter_fields: [field])
    base = CanvasG::ShaderParameters.zeroed(64)
    library["sky"] = CanvasScene::Material2D.new(CanvasG::CanvasShaderPass.new(program, base))
    2.times { world.spawn(CanvasS::Scene3DRoot.new) }
    camera = world.spawn(CanvasS::Camera3D.perspective(Math::PI / 2), CanvasS::ScreenCamera3D.new, CanvasS::SkyMaterial3D.new("sky"))
    world.frame(0.01_f32)
    preview = -> { plugin.extract_camera(world, camera, 80, 40) || fail "Missing camera preview" }
    [world.resource(CanvasScene::RenderQueue).compose, preview.call].each do |drawing|
      drawing.size.should eq(3)
      op = drawing[0].as(CanvasG::PrimitiveOp)
      op.primitive.each_draw do |draw|
        pass = draw.material.effect.as(CanvasG::CanvasShaderPass)
        basis = pass.parameters.should_not(be_nil).values(field)
        basis[0].as(Float32).should be_close(2, 0.001)
        basis[5].as(Float32).should be_close(1, 0.001)
        basis[10].should eq(-1_f32)
      end
      drawing[1].should be_a(CanvasG::View3DOp)
      drawing[2].should be_a(CanvasG::View3DOp)
    end
    camera << CanvasS::Camera3D.orthographic(10)
    camera << CanvasS::Transform3D.new(position: Garnet::Math::Vec3.new(30, 50, 100))
    preview.call[0].as(CanvasG::PrimitiveOp).primitive.each_draw do |draw|
      pass = draw.material.effect.as(CanvasG::CanvasShaderPass)
      basis = pass.parameters.should_not(be_nil).values(field)
      basis[0].should eq(0_f32)
      basis[5].should eq(0_f32)
      basis[10].should eq(-1_f32)
    end
    base.values(field).should eq([0_f32] * 12)
    camera << CanvasS::SkyMaterial3D.new("sky", enabled: false)
    preview.call.size.should eq(2)
    camera << CanvasS::SkyMaterial3D.new("missing")
    camera << CanvasS::PostProcess3D.new(skybox: CanvasG::Drawing.white)
    preview.call.size.should eq(3)
  ensure
    world.try &.close
  end
end
