#!/usr/bin/env ruby
# frozen_string_literal: true

root = File.expand_path("..", __dir__)
# Everything shipped, not just the two original files: the viewport tool and the
# vendored support library run on the same Ruby 2.2 as main.rb does.
ruby_paths = [File.join(root, "tile_crafter.rb")] +
             Dir[File.join(root, "tile_crafter", "*.rb")].sort +
             Dir[File.join(root, "tile_crafter", "support", "*.rb")].sort
html_path = File.join(root, "tile_crafter", "dialog.html")
css_path = File.join(root, "tile_crafter", "redesign.css")
errors = []

# SketchUp 2017 embeds Ruby 2.2. RuboCop's TargetRubyVersion catches syntax; this
# list catches common newer core methods that still parse successfully on 2.2.
ruby_22_forbidden = {
  /\.positive\?\b/ => "Numeric#positive? (Ruby 2.3)",
  /\.negative\?\b/ => "Numeric#negative? (Ruby 2.3)",
  /\.dig\s*\(/ => "Object#dig (Ruby 2.3)",
  /\.match\?\s*\(/ => "Regexp/String#match? (Ruby 2.4)",
  /\.yield_self\b/ => "Object#yield_self (Ruby 2.5)",
  /\.then\s*(?:\{|do\b)/ => "Object#then (Ruby 2.6)",
  /\.filter\s*(?:\{|do\b)/ => "Enumerable#filter (Ruby 2.6)",
  /\.filter_map\b/ => "Enumerable#filter_map (Ruby 2.7)",
  /\.transform_(?:keys|values)\b/ => "Hash#transform_keys/values (Ruby 2.4/2.5)",
  /\.delete_(?:prefix|suffix)\b/ => "String#delete_prefix/delete_suffix (Ruby 2.5)",
  /\.casecmp\?\b/ => "String#casecmp? (Ruby 2.4)"
}
ruby_paths.each do |path|
  source = File.read(path, encoding: "UTF-8")
  ruby_22_forbidden.each do |pattern, label|
    source.each_line.with_index(1) do |line, number|
      next unless line =~ pattern
      errors << "#{File.basename(path)}:#{number}: #{label}"
    end
  end
end

html = File.read(html_path, encoding: "UTF-8")
# Every dialog script, including its external UI adapter and styles isolation,
# runs in the same Chromium 52 as the bridge and inline settings code.
javascript_sources = {}
html.scan(/<script\b([^>]*)>(.*?)<\/script>/mi).each_with_index do |(attributes, inline), index|
  src = attributes[/\bsrc\s*=\s*["']([^"']+)["']/i, 1]
  unless src
    javascript_sources["dialog inline script #{index + 1}"] = inline
    next
  end
  # Remote URLs are not shipped files. Local references must resolve so missing
  # assets fail this check instead of silently falling out of its coverage.
  next if src =~ %r{\A(?:[a-z][a-z0-9+.-]*:|//)}i
  path = File.expand_path(src.split(/[?#]/, 2).first, File.dirname(html_path))
  unless File.file?(path)
    errors << "dialog script not found: #{src}"
    next
  end
  javascript_sources[src] = File.read(path, encoding: "UTF-8")
end
cef_52_forbidden = {
  /=>/ => "arrow function",
  /\b(?:let|const)\s+[A-Za-z_$]/ => "let/const declaration",
  /`/ => "template literal",
  /\?\./ => "optional chaining",
  /\?\?/ => "nullish coalescing",
  /\basync\s+function\b|\bawait\b/ => "async/await",
  /\.\.\./ => "spread/rest syntax",
  /\bfor\s*\([^)]*\bof\b/ => "for…of loop",
  /\.padStart\s*\(|\.padEnd\s*\(/ => "String#padStart/padEnd",
  /\.flat(?:Map)?\s*\(|Object\.fromEntries\s*\(/ => "post-CEF52 collection API"
}
javascript_sources.each do |name, javascript|
  # Block comments are documentation, not code: a usage example showing what the
  # file replaces must not itself fail the scan.
  code = javascript.gsub(%r{/\*.*?\*/}m) { |comment| comment.gsub(/[^\n]/, " ") }
  cef_52_forbidden.each do |pattern, label|
    match = code.match(pattern)
    next unless match
    line = code[0...match.begin(0)].count("\n") + 1
    errors << "#{name} line #{line}: #{label} is unsupported by Chromium 52"
  end
end

unless File.file?(css_path)
  errors << "dialog stylesheet not found: redesign.css"
else
  css = File.read(css_path, encoding: "UTF-8")
  css_code = css.gsub(%r{/\*.*?\*/}m) { |comment| comment.gsub(/[^\n]/, " ") }
  legacy_css_requirements = {
    "dynamic viewport fallback" => %w[100dvh 100vh],
    "inset fallback" => %w[inset "top:43px;right:0;bottom:0;left:0"],
    "focus-visible fallback" => %w[focus-visible "button:focus"],
    "flex gap fallback" => %w["gap:" ".tc-no-flex-gap"]
  }
  legacy_css_requirements.each do |label, tokens|
    missing = tokens.reject { |token| css_code.include?(token.delete('"')) }
    errors << "redesign.css missing #{label}: #{missing.join(', ')}" unless missing.empty?
  end
end

if errors.empty?
  puts "Legacy host verification passed (Ruby 2.2 / Chromium 52; #{javascript_sources.length} dialog scripts and CSS fallbacks)."
else
  warn errors.map { |error| "- #{error}" }.join("\n")
  exit 1
end
