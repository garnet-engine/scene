class Garnet::Scene
  # How a `SpriteClip` continues after its last frame.
  enum AnimationMode
    # Restart from the first frame.
    Loop
    # Stop on the last frame and emit `AnimationFinished`.
    Once
    # Play backwards to the first frame, then forwards again.
    PingPong
  end

  # An immutable sequence of sprite frames with per-frame durations.
  #
  # *events* attaches named markers to frame indices; `SpriteAnimation`
  # emits an `AnimationEvent` whenever playback enters a marked frame.
  #
  # ```
  # frames = Graphics::TextureRegion.new(sheet).grid(32, 32)
  # run = SpriteClip.new(frames[0, 6], fps: 12, events: {2 => "step", 5 => "step"})
  # attack = SpriteClip.new(frames[6, 4], durations: [80.milliseconds] * 4, mode: :once)
  # ```
  class SpriteClip
    getter frames : Array(Graphics::TextureRegion)
    getter durations : Array(Time::Span)
    getter mode : AnimationMode
    getter name : String
    getter events : Hash(Int32, Array(String))

    # Creates a clip whose frames each last `1 / fps` seconds.
    def self.new(frames : Enumerable(Graphics::TextureRegion), *, fps : Number, mode : AnimationMode = :loop,
                 name : String = "", events : Hash(Int32, String) | Hash(Int32, Array(String)) = {} of Int32 => String) : self
      raise ArgumentError.new("SpriteClip fps must be positive") unless fps.to_f64.finite? && fps > 0
      list = frames.to_a
      new(list, durations: Array(Time::Span).new(list.size, (1.0 / fps.to_f64).seconds), mode: mode, name: name, events: events)
    end

    # Creates a clip with an explicit duration per frame.
    def initialize(frames : Enumerable(Graphics::TextureRegion), *, durations : Enumerable(Time::Span), @mode : AnimationMode = :loop,
                   @name : String = "", events : Hash(Int32, String) | Hash(Int32, Array(String)) = {} of Int32 => String)
      @frames = frames.to_a
      @durations = durations.to_a
      raise ArgumentError.new("SpriteClip requires at least one frame") if @frames.empty?
      raise ArgumentError.new("SpriteClip needs one duration per frame") unless @durations.size == @frames.size
      raise ArgumentError.new("SpriteClip durations must be positive") unless @durations.all?(&.positive?)
      @events = {} of Int32 => Array(String)
      events.each do |frame, names|
        raise ArgumentError.new("SpriteClip event frame #{frame} is out of range") unless 0 <= frame < @frames.size
        @events[frame] = names.is_a?(String) ? [names] : names.dup
      end
    end

    # Number of frames.
    def size : Int32
      @frames.size
    end

    # Total duration of one pass through the frames.
    def duration : Time::Span
      @durations.sum(Time::Span.zero)
    end
  end

  # Emitted (via `World#emit`) when a `AnimationMode::Once` clip finishes.
  record AnimationFinished, entity : Entity, clip : SpriteClip

  # Emitted when playback enters a frame that carries a marker.
  record AnimationEvent, entity : Entity, clip : SpriteClip, name : String, frame : Int32

  module Components
    # Plays a `SpriteClip` on the entity's `Graphics::Components::Sprite`.
    #
    # The animation system (in `Scene::Plugin`) advances playback by
    # `speed` times the frame time and swaps the sprite's region, keeping its
    # size, anchor, tint and flips. Control it through `Mut`:
    #
    # ```
    # entity.mut(SpriteAnimation).play(jump)
    # entity.mut(SpriteAnimation).pause
    # ```
    struct SpriteAnimation < Garnet::Component
      getter clip : SpriteClip
      getter speed : Float32
      getter? playing : Bool
      # Current frame index.
      getter frame : Int32
      # Seconds spent in the current frame.
      getter elapsed : Float32 = 0_f32
      # Reports whether a `Once` clip reached its end.
      getter? finished : Bool = false
      # :nodoc:
      getter direction : Int32 = 1

      def initialize(@clip, speed : Number = 1, @playing = true, @frame = 0)
        @speed = speed.to_f32
        raise ArgumentError.new("Animation speed must be finite and nonnegative") unless @speed.finite? && @speed >= 0
        raise ArgumentError.new("Animation frame is out of range") unless 0 <= @frame < @clip.size
      end

      # The region for the current frame.
      def region : Graphics::TextureRegion
        clip.frames[frame]
      end

      # Switches to *clip* from its first frame and plays. Does nothing when
      # *clip* is already playing unless *restart* is true.
      def play(clip : SpriteClip, restart : Bool = false) : Nil
        return if clip.same?(@clip) && @playing && !@finished && !restart
        @clip = clip
        @frame = 0
        @elapsed = 0_f32
        @direction = 1
        @finished = false
        @playing = true
      end

      # Stops advancing without changing the frame.
      def pause : Nil
        @playing = false
      end

      # Continues advancing.
      def resume : Nil
        @playing = true
      end

      # Restarts the current clip from its first frame.
      def restart : Nil
        play(@clip, restart: true)
      end

      # :nodoc:
      # Advances by *seconds*; yields each entered frame and `-1` on finishing.
      def advance(seconds : Float32, & : Int32 ->) : Nil
        return unless @playing && !@finished
        @elapsed += seconds * @speed
        frames = @clip.size
        guard = 0
        loop do
          duration = @clip.durations[@frame].total_seconds.to_f32
          break if @elapsed < duration
          guard += 1
          if guard > frames * 4 + 64
            # Skip whole cycles after very long frames instead of iterating them.
            @elapsed = @elapsed % duration
            break
          end
          @elapsed -= duration
          next_frame = @frame + @direction
          case @clip.mode
          in .loop?
            next_frame = 0 if next_frame >= frames
          in .once?
            if next_frame >= frames
              @finished = true
              @elapsed = 0_f32
              yield -1
              break
            end
          in .ping_pong?
            if frames == 1
              next_frame = 0
            elsif next_frame >= frames
              @direction = -1
              next_frame = frames - 2
            elsif next_frame < 0
              @direction = 1
              next_frame = 1
            end
          end
          @frame = next_frame
          yield @frame
        end
      end
    end
  end

  # `PostUpdate` order of the sprite animation system (before transforms).
  ANIMATION_ORDER = -1100

  # Sprite animation system. Installed by `Scene::Plugin`.
  module Animations
    # Advances every playing `SpriteAnimation` by *seconds* and updates sprites.
    def self.advance(world : World, seconds : Float32) : Nil
      world.query(Mut(Components::SpriteAnimation), Mut(Graphics::Components::Sprite)) do |entity, animation, sprite|
        value = animation.value
        if value.playing? && !value.finished?
          clip = value.clip
          value.advance(seconds) do |frame|
            if frame < 0
              world.emit(AnimationFinished.new(entity, clip))
            elsif names = clip.events[frame]?
              names.each { |name| world.emit(AnimationEvent.new(entity, clip, name, frame)) }
            end
          end
          animation.value = value
        end
        region = value.region
        current = sprite.value
        sprite.value = current.with_region(region) unless current.region == region
      end
    end
  end
end
