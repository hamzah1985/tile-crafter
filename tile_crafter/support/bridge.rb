# frozen_string_literal: true
# =============================================================================
#  Bridge — Ruby <-> HtmlDialog messaging
#
#  A port of the DESIGN of SketchUp Bridge by Aerilius (MIT licence, see
#  NOTICE.md), not of its code: the upstream distribution ships a webpack bundle
#  written in ES2017 (classes, async/await, spread), and this repo has to stay
#  parseable by SketchUp 2017's Chromium and by Ruby 2.2. This is the same
#  protocol at about a fifth of the size.
#
#  WHAT IT REPLACES
#
#      dlg.execute_script("setFaceCount(#{count}, #{area}, #{ok})") with a silent rescue
#
#  Three separate problems in one line. The values are interpolated straight
#  into JavaScript source, so any string containing a quote or a backslash
#  produces a syntax error rather than a value. The call is fire-and-forget, so
#  there is no way to read an answer back. And a silent rescue means when it does
#  break, nothing anywhere says so.
#
#      bridge.call("setFaceCount", count, area, ok)
#      bridge.get("collectForm").on_done { |form| build(form) }
#
#  Everything crosses as JSON, so a value is a value whatever is in it. #get
#  returns a Promise resolved with the JavaScript function's own return value.
#  A handler that raises rejects the JavaScript promise AND logs to the Ruby
#  console — a failure is never silent.
#
#  RUBY -> JS
#
#      bridge.call("name", arg, arg)          # no answer expected
#      bridge.get("name", arg).on_done { |v| }  # answer, or .on_error { |e| }
#
#  JS -> RUBY
#
#      bridge.on("name") { |ctx, a, b| ctx.resolve(result) }
#
#  The block's first argument is an ActionContext: #resolve settles the calling
#  JavaScript promise, #reject fails it. A block that simply returns a value
#  resolves with it, so the common case needs neither.
# =============================================================================

require "json"

module BogdanDemchenko
  module TileCrafter
    # A minimal Promise. Enough for the one shape this is used in — hand a value
    # (or an error) to a block, later — without pulling in a scheduler.
    class Promise
      class Error < StandardError; end

      def initialize
        @state = :pending
        @value = nil
        @on_resolve = []
        @on_reject = []
        return unless block_given?

        # The resolver form: Promise.new { |resolve, reject| ... }
        yield(method(:resolve), method(:reject))
      end

      def pending?
        @state == :pending
      end

      def resolve(*values)
        return self unless pending?

        @state = :resolved
        @value = values
        callbacks = @on_resolve
        @on_resolve = []
        @on_reject = []
        callbacks.each { |callback| invoke(callback, values) }
        self
      end

      def reject(*values)
        return self unless pending?

        @state = :rejected
        @value = values
        callbacks = @on_reject
        @on_resolve = []
        @on_reject = []
        # An unhandled rejection must not vanish. If nobody is listening yet the
        # value is kept, and #catch registered later still receives it.
        callbacks.each { |callback| invoke(callback, values) }
        self
      end

      # Named on_done / on_error rather than then / catch: `then` is a Ruby
      # keyword AND the name of an Object method added in Ruby 2.6, which this
      # repo's legacy verifier — rightly — greps for as a version violation. Two
      # words cost nothing and leave that gate able to do its job.
      def on_done(&block)
        case @state
        when :resolved then invoke(block, @value)
        when :pending then @on_resolve << block
        end
        self
      end

      def on_error(&block)
        case @state
        when :rejected then invoke(block, @value)
        when :pending then @on_reject << block
        end
        self
      end

      private

      def invoke(callback, values)
        callback.call(*values)
      rescue StandardError => error
        Bridge.log_error("promise callback", error)
      end
    end

    # Handed to every #on block as its first argument.
    class ActionContext
      def initialize(bridge, message_id)
        @bridge = bridge
        @id = message_id
        @settled = false
      end

      def settled?
        @settled
      end

      def resolve(*values)
        settle(true, values)
      end

      def reject(*values)
        settle(false, values.map { |value| value.is_a?(Exception) ? value.message : value })
      end

      # So a handler can reach the dialog directly when it needs to.
      def dialog
        @bridge.dialog
      end

      private

      def settle(success, values)
        return if @settled

        @settled = true
        # An id of nil means the dialog used Bridge.call and is not waiting for an
        # answer; sending one would be a call to a handler that does not exist.
        return if @id.nil?

        @bridge.send_raw("Bridge.__settle", [@id, success, values])
      end
    end

    class Bridge
      # Every message in both directions goes through this one action callback.
      # One registration rather than one per feature: SketchUp's Chromium has a
      # long-standing bug where callbacks registered after the dialog is showing
      # can silently overwrite each other.
      RECEIVE = "Bridge.receive"

      attr_reader :dialog

      def self.decorate(dialog)
        existing = nil
        if dialog.respond_to?(:bridge)
          begin
            existing = dialog.bridge
          rescue StandardError => error
            Bridge.log_error("bridge lookup", error)
          end
        end
        return dialog if existing.is_a?(Bridge) && existing.dialog.equal?(dialog)

        bridge = new(dialog)
        dialog.define_singleton_method(:bridge) { bridge }
        dialog
      end

      def initialize(dialog)
        @dialog = dialog
        @handlers = {}
        @pending = {}
        @counter = 0
        dialog.add_action_callback(RECEIVE) do |_context, payload|
          receive(payload)
        end
        add_default_handlers
      end

      # ---- Ruby -> JavaScript -------------------------------------------------

      # Fire and forget. The JavaScript side must have registered `name` with
      # Bridge.on — a name, not an expression, so nothing the dialog is sent can
      # be evaluated as code.
      def call(name, *parameters)
        raise ArgumentError, "name must be a String" unless name.is_a?(String)

        send_raw("Bridge.__invoke", [nil, name, parameters])
      end

      # Same, but resolved with whatever the JavaScript function returns (or the
      # value its own promise resolves with).
      def get(name, *parameters)
        raise ArgumentError, "name must be a String" unless name.is_a?(String)

        promise = Promise.new
        id = next_id
        @pending[id] = promise
        unless send_raw("Bridge.__invoke", [id, name, parameters])
          # A closed or unavailable HtmlDialog cannot ever send the settlement
          # message back. Reject immediately and drop the entry so a failed
          # request cannot leave a promise (and its captured callbacks) alive
          # for the rest of the SketchUp session.
          @pending.delete(id)
          promise.reject("Could not reach the dialog.")
        end
        promise
      end

      # ---- JavaScript -> Ruby -------------------------------------------------

      def on(name, &callback)
        raise ArgumentError, "name must be a String" unless name.is_a?(String)
        raise ArgumentError, "a block is required" unless block_given?

        @handlers[name] = callback
        self
      end

      def once(name, &callback)
        raise ArgumentError, "name must be a String" unless name.is_a?(String)
        raise ArgumentError, "a block is required" unless block_given?

        handlers = @handlers
        handlers[name] = proc do |*args|
          handlers.delete(name)
          callback.call(*args)
        end
        self
      end

      def off(name)
        @handlers.delete(name)
        self
      end

      # Reject requests that can no longer receive a JavaScript settlement when
      # the HtmlDialog closes, then release the dialog reference and callbacks.
      def close
        pending = @pending
        @pending = {}
        @handlers = {}
        @dialog = nil
        pending.each_value { |promise| promise.reject("Dialog closed.") }
        self
      end

      def handler?(name)
        @handlers.key?(name)
      end

      # ---- transport ----------------------------------------------------------

      # The single point where anything is written into the dialog. Everything
      # crosses as one JSON literal, which is the entire reason string escaping
      # stops being the caller's problem.
      def send_raw(js_function, arguments)
        return false unless @dialog
        return false unless js_function.is_a?(String) && js_function =~ /\A[A-Za-z_$][\w$]*(?:\.[A-Za-z_$][\w$]*)*\z/

        # U+2028/U+2029 are valid JSON string characters but old Chromium treats
        # them as JavaScript line terminators. Escape them before embedding the
        # literal in execute_script so a pasted preset/image name cannot break the
        # whole bridge call.
        json = JSON.generate(Bridge.json_safe(arguments))
        json = json.gsub("\u2028", "\\u2028").gsub("\u2029", "\\u2029")
        script = "#{js_function}(#{json});"
        @dialog.execute_script(script)
        true
      rescue StandardError => error
        Bridge.log_error("could not reach the dialog", error)
        false
      end

      def self.log_error(context, error)
        message = "Bridge: #{context} — #{error.class}: #{error.message}"
        # Once per distinct failure per session (shared Ruby Console).
        @logged_errors ||= {}
        @logged_errors[message] = (@logged_errors[message] || 0) + 1
        return nil unless @logged_errors[message] == 1

        if defined?(SKETCHUP_CONSOLE) && SKETCHUP_CONSOLE
          SKETCHUP_CONSOLE.write("#{message}\n")
          Array(error.backtrace).first(8).each { |line| SKETCHUP_CONSOLE.write("  #{line}\n") }
        else
          warn message
        end
        nil
      end

      # SketchUp values such as Point3d, entities, and exceptions are useful in
      # Ruby handlers but are not JSON values.  Convert them at the transport
      # boundary so a diagnostic/status callback cannot leave a Bridge#get
      # promise pending because JSON.generate raised halfway through dispatch.
      def self.json_safe(value, seen = {}.compare_by_identity)
        case value
        when NilClass, TrueClass, FalseClass, String
          value
        when Numeric
          value.respond_to?(:finite?) && !value.finite? ? nil : value
        when Exception
          value.message.to_s
        when Array
          return nil if seen[value]

          seen[value] = true
          result = value.map { |item| json_safe(item, seen) }
          seen.delete(value)
          result
        when Hash
          return nil if seen[value]

          seen[value] = true
          result = {}
          value.each { |key, item| result[key.to_s] = json_safe(item, seen) }
          seen.delete(value)
          result
        else
          value.to_s
        end
      end

      private

      def next_id
        @counter += 1
        "r#{@counter}"
      end

      # One inbound message from the dialog.
      def receive(payload)
        message = payload.is_a?(String) ? JSON.parse(payload) : payload
        if message.is_a?(Hash)
          normalized = {}
          message.each { |key, value| normalized[key.to_s] = value }
          message = normalized
        end
        return unless message.is_a?(Hash)

        case message["kind"]
        when "settle" then settle_pending(message)
        else dispatch(message)
        end
      rescue StandardError => error
        Bridge.log_error("malformed message from the dialog", error)
      end

      # A reply to something Ruby asked for with #get.
      def settle_pending(message)
        promise = @pending.delete(message["id"])
        return unless promise

        values = Array(message["parameters"])
        message["success"] ? promise.resolve(*values) : promise.reject(*values)
      end

      # A call the dialog made with Bridge.call / Bridge.get.
      def dispatch(message)
        name = message["name"]
        context = ActionContext.new(self, message["id"])
        handler = @handlers[name]
        unless handler
          context.reject("No Ruby handler named #{name.inspect}")
          Bridge.log_error("unhandled dialog call", ArgumentError.new("no handler named #{name.inspect}"))
          return
        end

        result = handler.call(context, *Array(message["parameters"]))
        # A handler that just returns a value is the common case; resolving with
        # it saves every one of them from ending in an explicit ctx.resolve.
        context.resolve(result) unless context.settled?
      rescue StandardError => error
        # Both halves matter: the dialog needs its promise to fail so its own
        # error path runs, and the developer needs the backtrace.
        context.reject(error.message) if context && !context.settled?
        Bridge.log_error("handler #{name.inspect} raised", error)
      end

      def add_default_handlers
        # The dialog's console, wired to Ruby's. Together with the window.onerror
        # hook in bridge.js this is what ends "the dialog did nothing and said
        # nothing".
        on("Bridge.puts") do |_context, *arguments|
          message = arguments.map { |argument| argument.to_s }.join(" ")
          if defined?(SKETCHUP_CONSOLE) && SKETCHUP_CONSOLE
            SKETCHUP_CONSOLE.write("#{message}\n")
          else
            warn message
          end
          nil
        end

        on("Bridge.error") do |_context, type, message, backtrace|
          text = "Bridge: JavaScript #{type}: #{message}"
          if defined?(SKETCHUP_CONSOLE) && SKETCHUP_CONSOLE
            SKETCHUP_CONSOLE.write("#{text}\n")
            Array(backtrace).first(8).each { |line| SKETCHUP_CONSOLE.write("  #{line}\n") }
          else
            warn text
          end
          nil
        end
      end
    end
  end
end
