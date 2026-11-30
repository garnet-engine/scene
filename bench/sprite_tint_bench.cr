# Extraction cost of sprites whose tint was changed through `Mut` after
# construction. Not a spec; run with:
#
#   eval "$(scripts/garnet env --for scene/spec)"
#   crystal run --release scene/bench/sprite_tint_bench.cr
#
# Environment knobs: COUNT (10000), RUNS (31).
#
# Columns: median `Plugin#submit` time and heap bytes allocated per frame,
# for sprites that kept their constructed tint (`constructed`) and sprites
# retinted once through `Mut` (`retinted`). Every frame allocates its drawing
# and one `PrimitiveOp` per sprite either way; a stale tint cache also
# allocated a `MeshPrimitive`, `Draw` and `Material` per sprite per frame.
require "../src/garnet-scene"

alias G = Garnet::Graphics
alias S = Garnet::Scene::Components

COUNT = ENV.fetch("COUNT", "10000").to_i
RUNS  = ENV.fetch("RUNS", "31").to_i

def median(values : Array(Float64)) : Float64
  values.sort[values.size // 2]
end

def measure(retint : Bool) : Tuple(Float64, Float64)
  world = Garnet::World.new
  plugin = Garnet::Scene::Plugin.new
  world.add_plugin(plugin)
  world.resource(Garnet::Scene::Screen).resize(1280, 720)
  region = G::TextureRegion.new(G::Drawing.white)
  COUNT.times do |index|
    world.spawn(G::Components::Sprite.new(region, 4, 4), S::Transform.new(x: index % 320, y: index // 320))
  end
  if retint
    world.query(Garnet::Mut(G::Components::Sprite)) { |_, sprite| sprite.tint = Garnet::Color.new(1_f32, 0.5_f32, 0.25_f32, 1_f32) }
  end
  queue = world.resource(Garnet::Scene::RenderQueue)
  Garnet::Scene::Transforms.propagate(world)
  3.times { plugin.submit(world); queue.clear }
  times = [] of Float64
  bytes = [] of Float64
  RUNS.times do
    before = GC.stats.total_bytes
    started = Time.instant
    plugin.submit(world)
    times << (Time.instant - started).total_microseconds
    bytes << (GC.stats.total_bytes - before).to_f64
    queue.clear
  end
  {median(times), median(bytes)}
end

puts "#{COUNT} sprites, median of #{RUNS} frames"
{false, true}.each do |retint|
  time, bytes = measure(retint)
  puts "%-12s %9.1f µs  %10.0f bytes/frame  %6.1f bytes/sprite" % {retint ? "retinted" : "constructed", time, bytes, bytes / COUNT}
end
