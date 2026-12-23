#!/usr/bin/env node
"use strict";
// The dialog schematic (tile_crafter/custom-tile.js) must lay tiles exactly where
// Ruby (support/custom_tile.rb) will build them. Ruby produces the reference
// layouts; the JavaScript twin is held to them.
//   node scripts/verify_custom_tile.js
const assert = require("assert");
const path = require("path");
const { execFileSync } = require("child_process");

const root = path.resolve(__dirname, "..");
const Tile = require(path.join(root, "tile_crafter", "custom-tile.js"));

const cases = [
  { name: "finger tile, half bond", def: { shape: "capsule", round: 0.5, nest: 1, facing: "up", axis: "rows", points: [] }, w: 3, h: 12, g: 0.25, s: 0.5 },
  { name: "half interlock", def: { shape: "capsule", round: 0.5, nest: 0.5, facing: "up", axis: "rows", points: [] }, w: 3, h: 12, g: 0.25, s: 0.5 },
  { name: "columns shift", def: { shape: "capsule", round: 0.5, nest: 1, facing: "up", axis: "columns", points: [] }, w: 12, h: 3, g: 0.25, s: 0.5 },
  { name: "alternating arches", def: { shape: "arch", round: 1, nest: 1, facing: "alternate", axis: "rows", points: [] }, w: 4, h: 8, g: 0.2, s: 0.5 },
  { name: "flipped pointed", def: { shape: "pointed", round: 0.5, nest: 1, facing: "down", axis: "rows", points: [] }, w: 4, h: 8, g: 0.2, s: 0.33 },
  { name: "elongated hexagon", def: { shape: "hexagon", round: 0.5, nest: 1, facing: "up", axis: "rows", points: [] }, w: 4, h: 6, g: 0.2, s: 0.5 },
  { name: "chamfered square", def: { shape: "chamfer", round: 0.4, nest: 1, facing: "up", axis: "rows", points: [] }, w: 6, h: 6, g: 0.2, s: 0 },
  { name: "diamond", def: { shape: "diamond", round: 0.5, nest: 1, facing: "up", axis: "rows", points: [] }, w: 4, h: 6, g: 0.2, s: 0.5 },
  { name: "captured outline", def: { shape: "polygon", round: 0.5, nest: 1, facing: "alternate", axis: "rows", points: [[0, 0.1], [0.9, 0], [1, 0.8], [0.2, 1]] }, w: 5, h: 5, g: 0.2, s: 0.3 },
  { name: "no grout", def: { shape: "rounded", round: 0.7, nest: 1, facing: "up", axis: "rows", points: [] }, w: 5, h: 5, g: 0, s: 0.5 },
  { name: "zero-grout rectangles", def: { shape: "rectangle", nest: 1, facing: "up", axis: "rows", points: [] }, w: 5, h: 10, g: 0, s: 0.5 }
];
const BOX = [0, 0, 30, 30];

const reference = JSON.parse(execFileSync("ruby", ["-rjson", "-e", `
  require ${JSON.stringify(path.join(root, "tile_crafter", "support", "custom_tile"))}
  CT = BogdanDemchenko::TileCrafter::CustomTile
  cases = JSON.parse(ARGF.read, symbolize_names: true)
  out = cases.map do |c|
    CT.cells(CT.normalize(c[:def]), *${JSON.stringify(BOX)}, c[:w], c[:h], c[:g], c[:s])
  end
  puts JSON.generate(out)
`], { input: JSON.stringify(cases), encoding: "utf8" }));

let checks = 0;
cases.forEach(function (c, index) {
  const laid = [];
  Tile.cells(c.def, BOX[0], BOX[1], BOX[2], BOX[3], c.w, c.h, c.g, c.s, function (poly) { laid.push(poly); });
  const expected = reference[index];
  if (c.name === "zero-grout rectangles") {
    const rows = [...new Set(laid.map(poly => Math.min(...poly.map(point => point[1]))))].sort((a, b) => a - b);
    assert(rows.length > 2);
    rows.slice(1).forEach((row, i) => assert(Math.abs(row - rows[i] - c.h) < 1e-7));
  }
  assert.strictEqual(laid.length, expected.length, c.name + ": tile count");
  checks++;
  laid.forEach(function (poly, i) {
    assert.strictEqual(poly.length, expected[i].length, c.name + ": vertex count of tile " + i);
    poly.forEach(function (point, k) {
      assert.ok(Math.abs(point[0] - expected[i][k][0]) < 1e-7 && Math.abs(point[1] - expected[i][k][1]) < 1e-7,
        c.name + ": tile " + i + " vertex " + k + " differs from Ruby");
    });
  });
  checks++;
});

// The dialog only ever hands over clamped definitions, but the engine itself must
// survive the extremes the dialog allows.
[0, 1].forEach(function (nest) {
  Tile.SHAPES.forEach(function (shape) {
    const def = { shape: shape, round: 1, nest: nest, facing: "alternate", axis: "columns", points: [[0, 0], [1, 0.2], [0.7, 1]] };
    const laid = [];
    Tile.cells(def, 0, 0, 50, 50, 5, 9, 0.5, 1, function (poly) { laid.push(poly); });
    assert.ok(laid.length > 0, shape + " lays tiles at nest " + nest);
    checks++;
  });
});

console.log("Custom tile layout verification passed (" + checks + " checks).");
