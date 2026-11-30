# 3D extraction with sequential versus parallel view culling. Not a spec;
# run with (MT flags must be separate arguments):
#
#   eval "$(scripts/garnet env --for scene/spec)"
#   crystal run --release -Dpreview_mt -Dexecution_context scene/bench/cull_bench.cr
#
# Environment knobs: COUNTS ("10000,50000,100000"), RUNS (31), CHUNK (2048).
#
# Each candidate is a `MeshDrawable3D` under one of 64 groups, placed so
# that roughly half fall inside the view. Columns:
#
# - `extract_3d`: median `Scene#extract_3d` time with
#   `parallel_cull_threshold` at `Int32::MAX` (sequential) and at 0
#   (parallel on `World#jobs`). Includes the sequential traversal,
#   extractor callbacks, compaction and the blended sort.
# - `cull`: median time of the cull phase alone (`Culler3D#cull`) over the
#   same candidates, sequential versus `parallel_for`.
require "../src/garnet-scene"

alias M = Garnet::Math
alias G = Garnet::Graphics
alias C = Garnet::Scene::Components

COUNTS = ENV.fetch("COUNTS", "10000,50000,100000").split(',').map(&.to_i)
RUNS   = ENV.fetch("RUNS", "31").to_i
CHUNK  = ENV.fetch("CHUNK", Garnet::Scene::DEFAULT_CULL_CHUNK_SIZE.to_s).to_i

def median(values : Array(Float64)) : Float64
  values.sort[values.size // 2]
end

def format(micros : Float64) : String
  micros >= 1000 ? "#{(micros / 1000).round(2)} ms" : "#{micros.round(1)} µs"
end

def build(count : Int32) : Tuple(Garnet::World, Garnet::Entity, Garnet::Entity)
  world = Garnet::World.new
  root = world.create
  material = G::Material3D.new
  groups = Array.new(64) do |index|
    group = world.create(root)
    group << C::Transform3D.new(position: M::Vec3.new((index % 8 - 4).to_f32, (index // 8 - 4).to_f32, 0_f32))
    group
  end
  count.times do |index|
    node = world.create(groups[index % groups.size])
    node << C::Transform3D.new(position: M::Vec3.new(((index * 7) % 161 - 80).to_f32 * 0.5_f32,
      ((index * 3) % 97 - 48).to_f32 * 0.5_f32, -((index * 13) % 89).to_f32))
    node << C::MeshDrawable3D.new(G::Mesh3D::PLANE, material)
  end
  camera = world.create(root)
  camera << C::Camera3D.perspective(1.2, 0.1, 100)
  camera << C::Transform3D.new(position: M::Vec3.new(0_f32, 0_f32, 10_f32))
  {world, root, camera}
end

def sample(& : -> Nil) : Float64
  samples = [] of Float64
  3.times { yield }
  RUNS.times do
    started = Time.instant
    yield
    samples << (Time.instant - started).total_microseconds
  end
  median(samples)
end

jobs = Garnet::Jobs.shared
note = Garnet::Jobs::PARALLEL ? "#{jobs.worker_count} workers + caller" : "no MT flags (parallel_for runs inline)"
puts "#{RUNS} runs per cell, chunk #{CHUNK}, #{note}"
puts
puts "| candidates | visible | extract_3d seq | extract_3d par | speedup | cull seq | cull par | cull speedup |"
puts "| ---: | ---: | ---: | ---: | ---: | ---: | ---: | ---: |"
target = G::RenderTarget.new(1280, 720)
COUNTS.each do |count|
  world, root, camera = build(count)
  scene = Garnet::Scene.new
  scene.cull_chunk_size = CHUNK
  visible = 0
  scene.parallel_cull_threshold = Int32::MAX
  extract_seq = sample { visible = scene.extract_3d(root, camera, target).size }
  scene.parallel_cull_threshold = 0
  parallel_visible = 0
  extract_par = sample { parallel_visible = scene.extract_3d(root, camera, target).size }
  raise "visible counts differ" unless visible == parallel_visible

  # The cull phase alone, over the candidates extraction gathers.
  draws = [] of {G::Draw3D, Garnet::Entity}
  world.each_entity do |entity|
    if drawable = entity[C::MeshDrawable3D]?
      draws << {G::Draw3D.new(drawable.mesh, scene.world_transform_3d(entity), material: drawable.material), entity}
    end
  end
  view = scene.world_transform_3d(camera).inverse_affine_3d?.not_nil!
  projection = camera[C::Camera3D].projection(target.width.to_f32 / target.height) * view
  culler = Garnet::Scene::Culler3D.new
  fill = ->(cull_jobs : Garnet::Jobs?) do
    samples = [] of Float64
    (RUNS + 3).times do |run|
      culler.reset(projection)
      draws.each { |(draw, entity)| culler.add(draw, entity, visible: false) }
      started = Time.instant
      culler.cull(cull_jobs, CHUNK)
      samples << (Time.instant - started).total_microseconds if run >= 3
    end
    median(samples)
  end
  cull_seq = fill.call(nil)
  cull_par = fill.call(jobs)
  puts "| #{count} | #{visible} | #{format(extract_seq)} | #{format(extract_par)} | #{(extract_seq / extract_par).round(2)}x | #{format(cull_seq)} | #{format(cull_par)} | #{(cull_seq / cull_par).round(2)}x |"
end
