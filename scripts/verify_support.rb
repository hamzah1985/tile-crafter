#!/usr/bin/env ruby
# frozen_string_literal: true
#
# Checks the vendored Bridge (tile_crafter/support) without SketchUp.
#   ruby scripts/verify_support.rb
#
# The Bridge is the only thing standing between a preset name with a quote in it
# and a JavaScript syntax error that used to be swallowed by a silent rescue, so
# the round trip is worth asserting on directly: values go out as JSON, a
# handler that raises rejects the caller's promise instead of hanging it, and
# nothing fails quietly.

root = File.expand_path("..", __dir__)

require File.join(root, "tile_crafter", "support", "bridge")

include BogdanDemchenko::TileCrafter # rubocop:disable Style/MixinUsage

@checks = 0
@failed = 0

def check(label)
  @checks += 1
  return if yield

  @failed += 1
  puts "  FAIL: #{label}"
rescue StandardError => error
  @failed += 1
  puts "  FAIL: #{label} — raised #{error.class}: #{error.message}"
end

# Stands in for UI::HtmlDialog: records the JavaScript it is handed and lets a
# test play the part of the page answering back.
class FakeDialog
  attr_reader :scripts, :callbacks

  def initialize
    @scripts = []
    @callbacks = {}
  end

  def add_action_callback(name, &block)
    @callbacks[name] = block
  end

  def execute_script(script)
    @scripts << script
    script
  end

  # The dialog half of the protocol, as bridge.js would send it.
  def from_page(message)
    @callbacks["Bridge.receive"].call(nil, JSON.generate(message))
  end

  # Decode the last "Fn([...])" the bridge wrote, the way the page's JS would.
  def last_call
    script = @scripts.last
    return nil unless script

    name = script[/\A([\w.]+)\(/, 1]
    payload = script[/\A[\w.]+\((.*)\);\z/m, 1]
    [name, JSON.parse(payload)]
  end
end

puts "Bridge — Ruby to the page"
dialog = FakeDialog.new
bridge = Bridge.new(dialog)
check("it registers exactly one action callback") { dialog.callbacks.keys == ["Bridge.receive"] }

bridge.call("setFaceCount", 3, 12.5, 4, true)
name, args = dialog.last_call
check("a call names the handler and carries JSON") do
  name == "Bridge.__invoke" && args[1] == "setFaceCount" && args[2] == [3, 12.5, 4, true]
end

# The whole reason this exists: these strings used to be interpolated into
# JavaScript source, where each one is a syntax error.
awkward = %(Preset "Kitchen" \\ 50% — line1\nline2\u2028line3\u2029)
bridge.call("onError", awkward)
_name, args = dialog.last_call
check("a string with quotes, a backslash and a newline survives intact") { args[2] == [awkward] }
check("old Chromium line separators are escaped in the emitted script") do
  !dialog.scripts.last.include?("\u2028") && !dialog.scripts.last.include?("\u2029")
end
check("the emitted script is a single valid JSON call") do
  dialog.scripts.last.start_with?("Bridge.__invoke([") && dialog.scripts.last.end_with?("]);")
end

puts "Bridge — the page to Ruby"
seen = nil
bridge.on("persist") { |_ctx, payload| seen = payload; "saved" }
dialog.from_page("name" => "persist", "parameters" => [{ "tile_w" => 600 }], "id" => "j1")
check("the handler ran with the decoded parameters") { seen == { "tile_w" => 600 } }
_name, args = dialog.last_call
check("its return value settles the page's promise") do
  args[0] == "j1" && args[1] == true && args[2] == ["saved"]
end

check("a call with no id gets no reply") do
  before = dialog.scripts.length
  dialog.from_page("name" => "persist", "parameters" => [{}], "id" => nil)
  dialog.scripts.length == before
end

symbol_seen = false
bridge.on("symbol_payload") { |_ctx| symbol_seen = true; nil }
dialog.callbacks["Bridge.receive"].call(nil, { name: "symbol_payload", parameters: [], id: nil })
check("a Hash payload with symbol keys still dispatches") { symbol_seen }

opaque = Object.new
bridge.on("opaque_result") { |_ctx| opaque }
dialog.from_page("name" => "opaque_result", "parameters" => [], "id" => "j-opaque")
_name, args = dialog.last_call
check("non-JSON handler results are converted at the transport boundary") do
  args[0] == "j-opaque" && args[1] == true && args[2].first.is_a?(String)
end

# The old silent-rescue habit is exactly what this must not do.
logged = []
Bridge.define_singleton_method(:log_error) { |context, error| logged << [context, error.message] }
bridge.on("explode") { |_ctx| raise "boom" }
dialog.from_page("name" => "explode", "parameters" => [], "id" => "j2")
_name, args = dialog.last_call
check("a raising handler rejects the page's promise") { args[0] == "j2" && args[1] == false }
check("and it is logged rather than swallowed") { logged.any? { |entry| entry[1] == "boom" } }

class NoMethodDialog
  def add_action_callback(_name, &_block); end

  def execute_script(_script)
    raise NoMethodError, "undefined method 'encode_payload' for Bridge"
  end
end

logged.clear
check("an unrelated NoMethodError is not misclassified as a closed dialog") do
  Bridge.new(NoMethodDialog.new).call("init") == false &&
    logged.any? { |entry| entry[0] == "could not reach the dialog" }
end

closed_dialog = NoMethodDialog.new
def closed_dialog.execute_script(_script)
  raise "dialog is closed"
end
logged.clear
check("a closed dialog logs the error and preserves the fallback result") do
  Bridge.new(closed_dialog).call("init") == false &&
    logged.include?(["could not reach the dialog", "dialog is closed"])
end

logged.clear
dialog.from_page("name" => "no_such_handler", "parameters" => [], "id" => "j3")
_name, args = dialog.last_call
check("an unknown handler rejects rather than failing silently") { args[1] == false }
check("and says which name was missing") { logged.any? { |entry| entry[1].include?("no_such_handler") } }

puts "Bridge — get, and the promise"
promise = bridge.get("collectForm")
name, args = dialog.last_call
request_id = args[0]
check("get sends a request carrying an id") { name == "Bridge.__invoke" && !request_id.nil? }

got = nil
promise.on_done { |value| got = value }
dialog.from_page("kind" => "settle", "id" => request_id, "success" => true,
                 "parameters" => [{ "tile_w" => 600 }])
check("the promise resolves with the page's answer") { got == { "tile_w" => 600 } }

failed = nil
bridge.get("collectForm").on_error { |reason| failed = reason }
_name, args = dialog.last_call
dialog.from_page("kind" => "settle", "id" => args[0], "success" => false, "parameters" => ["nope"])
check("a rejected answer reaches on_error") { failed == "nope" }

# Registering the callback after the answer arrived must still work, or a fast
# reply would be lost.
late = nil
promise2 = bridge.get("collectForm")
_name, args = dialog.last_call
dialog.from_page("kind" => "settle", "id" => args[0], "success" => true, "parameters" => [42])
promise2.on_done { |value| late = value }
check("an answer that arrived first is not lost") { late == 42 }

# A transport failure must settle and release a request instead of leaving an
# unreachable Promise and callback retained in Bridge#@pending forever.
class UnavailableDialog
  def add_action_callback(_name, &_block); end

  def execute_script(_script)
    raise "dialog is closed"
  end
end

transport_error = nil
transport_promise = Bridge.new(UnavailableDialog.new).get("collectForm")
transport_promise.on_error { |reason| transport_error = reason }
check("an unavailable dialog rejects get immediately") do
  !transport_promise.pending? && transport_error == "Could not reach the dialog."
end
check("an unavailable fire-and-forget call reports transport failure") do
  Bridge.new(UnavailableDialog.new).call("init") == false
end

decorated = FakeDialog.new
Bridge.decorate(decorated)
first_decorated_bridge = decorated.bridge
Bridge.decorate(decorated)
check("decorating a dialog twice preserves its original bridge") do
  decorated.bridge.equal?(first_decorated_bridge) && decorated.callbacks.keys == ["Bridge.receive"]
end

once_bridge = Bridge.new(FakeDialog.new)
check("once requires a block") do
  begin
    once_bridge.once("missing_block")
    false
  rescue ArgumentError
    true
  end
end

closed_dialog = FakeDialog.new
closed_bridge = Bridge.new(closed_dialog)
closed_error = nil
closed_promise = closed_bridge.get("collectForm")
closed_promise.on_error { |reason| closed_error = reason }
closed_bridge.close
check("closing a dialog rejects and releases pending requests") do
  !closed_promise.pending? && closed_error == "Dialog closed." &&
    closed_bridge.dialog.nil? && closed_bridge.instance_variable_get(:@pending).empty? &&
    closed_bridge.instance_variable_get(:@handlers).empty?
end

logged.clear
check("malformed input is reported, not raised") do
  dialog.callbacks["Bridge.receive"].call(nil, "{not json")
  !logged.empty?
end

puts
if @failed.zero?
  puts "Bridge verification passed (#{@checks} checks)."
else
  warn "#{@failed} of #{@checks} checks FAILED"
  exit 1
end
