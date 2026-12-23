#!/usr/bin/env ruby
# frozen_string_literal: true
# One X.MMDD.HHMM identity. Generated from the build machine's local clock.
require "date"
require "json"
ROOT = File.expand_path("..", __dir__)
CONFIG = JSON.parse(File.read(File.join(__dir__, "versions.json"))).fetch("tile_crafter")
LEDGER = File.join(__dir__, "released", "tile_crafter.txt")
def read_file(name)
  File.read(File.join(ROOT, CONFIG.fetch(name)), encoding: "UTF-8")
end
def version
  read_file("loader")[/^\s*VERSION = "([^"]+)"/, 1] || abort("VERSION missing")
end
def released_versions
  File.readlines(LEDGER).map { |line| line.split("\t").first.to_s.strip }
end
def check
  current = version
  abort("Expected X.MMDD.HHMM version, got #{current}") unless current =~ /\A\d+\.\d{4}\.\d{4}\z/
  abort("Runtime version differs") unless read_file("runtime")[/^\s*RELEASE_VERSION = "([^"]+)"/, 1] == current
  abort("Dialog version differs") unless read_file("html")[/name="tile-crafter-version" content="([^"]+)"/, 1] == current
  %w[html ui].each do |name|
    stamps = read_file(name).scan(/\?v=([^"'\\\s<>]+)/).flatten
    abort("#{name} cache version differs") unless !stamps.empty? && stamps.all? { |stamp| stamp == current }
  end
  abort("README version differs") unless read_file("readme").include?("Submission version: **#{current}**.")
  abort("Old BUILD constant remains") if read_file("runtime") =~ /^\s*BUILD\s*=/
  current
end
command = ARGV.shift
abort("Expected tile_crafter") unless ARGV.shift == "tile_crafter"
case command
when "stamp", "bump-build"
  now = Time.now
  previous = version
  current = "#{CONFIG.fetch('major')}.#{now.strftime('%m%d.%H%M')}"
  abort("This minute's version is already used; build again next minute") if version == current || released_versions.include?(current) || File.exist?(File.join(ROOT, "dist", "tile_crafter-#{current}.rbz"))
  replacements = {
    "loader" => [/^(\s*VERSION = )"[^"]+"/, "\\1\"#{current}\""],
    "runtime" => [/^(\s*RELEASE_VERSION = )"[^"]+"/, "\\1\"#{current}\""],
    "readme" => [/Submission version: \*\*[^*]+\*\*\./, "Submission version: **#{current}**."]
  }
  replacements.each do |name, (pattern, replacement)|
    source = read_file(name)
    abort("Missing #{name} version marker") unless source.match(pattern)
    File.write(File.join(ROOT, CONFIG.fetch(name)), source.sub(pattern, replacement), mode: "wb")
  end
  %w[html ui].each do |name|
    source = read_file(name).gsub(/\?v=[^"'\\\s<>]+/, "?v=#{current}")
    source = source.sub(/(name="tile-crafter-version" content=")[^"]+/, "\\1#{current}") if name == "html"
    File.write(File.join(ROOT, CONFIG.fetch(name)), source, mode: "wb")
  end
  changelog = File.join(ROOT, "CHANGELOG.md")
  changelog_source = File.read(changelog, encoding: "UTF-8")
  heading = "## #{current} — #{now.strftime('%Y-%m-%d')}"
  if changelog_source.include?("## Unreleased")
    changelog_source = changelog_source.sub("## Unreleased", heading)
  elsif !released_versions.include?(previous) && !File.exist?(File.join(ROOT, "dist", "tile_crafter-#{previous}.rbz"))
    changelog_source = changelog_source.sub(/^## #{Regexp.escape(previous)}.*$/, heading)
  end
  File.write(changelog, changelog_source, mode: "wb")
  puts check
when "get"
  abort("Expected version") unless ARGV.shift == "version"
  puts version
when "check", "gate"
  current = check
  abort("#{current} has already been submitted") if command == "gate" && released_versions.include?(current)
  puts "Tile Crafter #{current}: metadata is consistent"
when "publish"
  current = check
  abort("Already submitted") if released_versions.include?(current)
  File.open(LEDGER, "ab") { |file| file.write("#{current}\t-\t#{Date.today.iso8601}\n") }
  puts "Recorded submitted version #{current}"
else
  abort("Usage: version.rb stamp|get|check|gate|publish tile_crafter [version]")
end
