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
