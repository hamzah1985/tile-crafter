/* Custom tile layout for the dialog schematic.
 *
 * A DOM-free mirror of support/custom_tile.rb: the same outlines, the same
 * bisection for how far each row tucks into the one below, the same lattice. It
 * only draws the schematic; Ruby builds the real geometry. scripts/verify_custom_tile.js
 * checks that both produce the same layout. Plain ES5 for SketchUp 2017's Chromium.
 */
(function (root) {
  "use strict";
  var EPS = 1e-9, ARC = 6;
  var SHAPES = ["rectangle", "rounded", "capsule", "arch", "pointed", "chamfer", "hexagon", "diamond", "polygon"];

  function rect(w, h) { return [[0, 0], [w, 0], [w, h], [0, h]]; }

  function arc(pts, cx, cy, r, from) {
    var i, a;
    if (r < EPS) { pts.push([cx, cy]); return; }
    for (i = 0; i <= ARC; i++) {
      a = (from + 90 * i / ARC) * Math.PI / 180;
      pts.push([cx + r * Math.cos(a), cy + r * Math.sin(a)]);
    }
  }

  // radii: [bottom-left, bottom-right, top-right, top-left]
  function rounded(w, h, radii) {
    var bl = Math.max(0, radii[0]), br = Math.max(0, radii[1]), tr = Math.max(0, radii[2]), tl = Math.max(0, radii[3]);
    var sums = [[bl + br, w], [tl + tr, w], [bl + tl, h], [br + tr, h]], scale = 1, i, p = [];
    for (i = 0; i < 4; i++) {
      if (sums[i][0] > sums[i][1] && sums[i][0] > EPS) scale = Math.min(scale, sums[i][1] / sums[i][0]);
    }
    bl *= scale; br *= scale; tr *= scale; tl *= scale;
    p.push([bl, 0], [w - br, 0]);
    arc(p, w - br, br, br, -90);
    p.push([w, h - tr]);
    arc(p, w - tr, h - tr, tr, 0);
    p.push([tl, h]);
    arc(p, tl, h - tl, tl, 90);
    p.push([0, bl]);
    arc(p, bl, bl, bl, 180);
    return p;
  }

  function cross(o, a, b) { return (a[0] - o[0]) * (b[1] - o[1]) - (a[1] - o[1]) * (b[0] - o[0]); }

  function hull(points) {
    var a = [], i, lo = [], up = [], sorted = points.slice().sort(function (p, q) { return p[0] - q[0] || p[1] - q[1]; });
    for (i = 0; i < sorted.length; i++) {
      if (!i || sorted[i][0] !== sorted[i - 1][0] || sorted[i][1] !== sorted[i - 1][1]) a.push(sorted[i]);
    }
    if (a.length < 3) return null;
    for (i = 0; i < a.length; i++) {
      while (lo.length >= 2 && cross(lo[lo.length - 2], lo[lo.length - 1], a[i]) <= EPS) lo.pop();
      lo.push(a[i]);
    }
    for (i = a.length - 1; i >= 0; i--) {
      while (up.length >= 2 && cross(up[up.length - 2], up[up.length - 1], a[i]) <= EPS) up.pop();
      up.push(a[i]);
    }
    lo.pop(); up.pop();
    a = lo.concat(up);
    return a.length >= 3 ? a : null;
  }

  function polygonPoints(unit, w, h) {
    var xs, ys, minx, miny, sx, sy;
    if (!unit || unit.length < 3) return rect(w, h);
    xs = unit.map(function (p) { return p[0]; });
    ys = unit.map(function (p) { return p[1]; });
    minx = Math.min.apply(null, xs); miny = Math.min.apply(null, ys);
    sx = Math.max.apply(null, xs) - minx; sy = Math.max.apply(null, ys) - miny;
    if (sx < EPS || sy < EPS) return rect(w, h);
    return unit.map(function (p) { return [(p[0] - minx) / sx * w, (p[1] - miny) / sy * h]; });
  }

  function outline(def, w, h) {
    var r = Number(def.round), halfMin = Math.min(w, h) / 2, pts, rise, c, t;
    switch (def.shape) {
      case "rectangle": pts = rect(w, h); break;
      case "rounded": pts = rounded(w, h, [r * halfMin, r * halfMin, r * halfMin, r * halfMin]); break;
      case "capsule": pts = rounded(w, h, [halfMin, halfMin, halfMin, halfMin]); break;
      case "arch": pts = rounded(w, h, [0, 0, r * w / 2, r * w / 2]); break;
      case "pointed":
        rise = Math.min(r * w, h * 0.9);
        pts = rise < EPS ? rect(w, h) : [[0, 0], [w, 0], [w, h - rise], [w / 2, h], [0, h - rise]];
        break;
      case "chamfer":
        c = Math.min(r * halfMin, halfMin - EPS);
        pts = [[c, 0], [w - c, 0], [w, c], [w, h - c], [w - c, h], [c, h], [0, h - c], [0, c]];
        break;
      case "hexagon":
        t = r * h / 2;
        pts = [[w / 2, 0], [w, t], [w, h - t], [w / 2, h], [0, h - t], [0, t]];
        break;
      case "diamond": pts = [[w / 2, 0], [w, h / 2], [w / 2, h], [0, h / 2]]; break;
      case "polygon": pts = polygonPoints(def.points, w, h); break;
      default: pts = rect(w, h);
    }
    return hull(pts) || rect(1, 1);
  }

  function turned(poly, w, h) { return poly.map(function (p) { return [w - p[0], h - p[1]]; }); }
  function transposed(poly) { return poly.map(function (p) { return [p[1], p[0]]; }).reverse(); }
  function shifted(poly, dx, dy) { return poly.map(function (p) { return [p[0] + dx, p[1] + dy]; }); }

  function bounds(poly) {
    var i, b = [Infinity, Infinity, -Infinity, -Infinity];
    for (i = 0; i < poly.length; i++) {
      b[0] = Math.min(b[0], poly[i][0]); b[1] = Math.min(b[1], poly[i][1]);
      b[2] = Math.max(b[2], poly[i][0]); b[3] = Math.max(b[3], poly[i][1]);
    }
    return b;
  }

  function overlap(a, b) {
    var sets = [a, b], s, i, j, poly, p, q, nx, ny, amin, amax, bmin, bmax, v;
    for (s = 0; s < 2; s++) {
      poly = sets[s];
      for (i = 0; i < poly.length; i++) {
        p = poly[i]; q = poly[(i + 1) % poly.length];
        nx = q[1] - p[1]; ny = p[0] - q[0];
        amin = Infinity; amax = -Infinity; bmin = Infinity; bmax = -Infinity;
        for (j = 0; j < a.length; j++) { v = a[j][0] * nx + a[j][1] * ny; amin = Math.min(amin, v); amax = Math.max(amax, v); }
        for (j = 0; j < b.length; j++) { v = b[j][0] * nx + b[j][1] * ny; bmin = Math.min(bmin, v); bmax = Math.max(bmax, v); }
        if (amax <= bmin + EPS || bmax <= amin + EPS) return false;
      }
    }
    return true;
  }

  function pointSegment(px, py, a, b) {
    var dx = b[0] - a[0], dy = b[1] - a[1], len2 = dx * dx + dy * dy;
    var t = len2 < EPS ? 0 : ((px - a[0]) * dx + (py - a[1]) * dy) / len2;
    t = Math.min(1, Math.max(0, t));
    return Math.sqrt(Math.pow(px - (a[0] + t * dx), 2) + Math.pow(py - (a[1] + t * dy), 2));
  }

  function distance(a, b) {
    var best = Infinity, pairs = [[a, b], [b, a]], k, i, j, d, pts, poly;
    if (overlap(a, b)) return 0;
    for (k = 0; k < 2; k++) {
      pts = pairs[k][0]; poly = pairs[k][1];
      for (i = 0; i < pts.length; i++) {
        for (j = 0; j < poly.length; j++) {
          d = pointSegment(pts[i][0], pts[i][1], poly[j], poly[(j + 1) % poly.length]);
          if (d < best) best = d;
        }
      }
    }
    return best;
  }

  function clear(lower, upper, shift, pitchX, rise, grout) {
    var lb = bounds(lower), k, moved, ub;
    for (k = -2; k <= 1; k++) {
      moved = shifted(upper, shift + k * pitchX, rise);
      ub = bounds(moved);
      if (ub[0] >= lb[2] + grout - EPS || ub[2] <= lb[0] - grout + EPS ||
          ub[1] >= lb[3] + grout - EPS || ub[3] <= lb[1] - grout + EPS) continue;
      if (grout <= 1e-7 ? overlap(lower, moved) : distance(lower, moved) < grout - 1e-7) return false;
    }
    return true;
  }

  function tightestRise(lower, upper, shift, pitchX, grout, stack) {
    var lo = 0, hi = stack, i, mid;
    if (stack <= EPS) return stack;
    for (i = 0; i < 36; i++) {
      mid = (lo + hi) / 2;
      if (clear(lower, upper, shift, pitchX, mid, grout)) hi = mid; else lo = mid;
    }
    return hi;
  }

  function rowRises(def, base, flipped, w, h, grout, stagger) {
    var pitchX = w + grout, shift = (stagger * pitchX) % pitchX, stack = h + grout, floor = stack / 2;
    var pairs = def.facing === "alternate" ? [[base, flipped], [flipped, base]] :
      (def.facing === "down" ? [[flipped, flipped]] : [[base, base]]);
    return pairs.map(function (pair) {
      var tight = tightestRise(pair[0], pair[1], shift, pitchX, grout, stack);
      var rise = stack - Number(def.nest) * (stack - tight);
      return Math.min(Math.max(rise, floor), stack);
    });
  }

  function mod(a, n) { return ((a % n) + n) % n; }

  function layRows(def, base, minx, miny, maxx, maxy, w, h, grout, stagger, emit) {
    var flipped = turned(base, w, h), rises = rowRises(def, base, flipped, w, h, grout, stagger), cycle = 0, i;
    var pitchX = w + grout, topRow, row, laps, within, y, poly, shift, x, col;
    for (i = 0; i < rises.length; i++) cycle += rises[i];
    topRow = Math.ceil((maxy - miny) / (cycle / rises.length)) + 3;
    for (row = -3; row <= topRow; row++) {
      laps = Math.floor(row / rises.length); within = row - laps * rises.length;
      y = miny + laps * cycle + (within === 0 ? 0 : rises[0]);
      if (y > maxy || y + h < miny) continue;
      poly = (def.facing === "down" || (def.facing === "alternate" && mod(row, 2) === 1)) ? flipped : base;
      shift = mod(row * stagger * pitchX, pitchX);
      x = minx + shift - pitchX; col = 0;
      while (x < maxx + pitchX) {
        if (x <= maxx && x + w >= minx) emit(shifted(poly, x, y), col, row);
        x += pitchX; col++;
      }
    }
  }

  // Calls emit(polygon, column, row) for every tile touching the box. "stagger" is
  // a 0..1 fraction of the tile pitch; w, h, grout share one unit.
  function cells(def, minx, miny, maxx, maxy, w, h, grout, stagger, emit) {
    w = Math.max(w, EPS); h = Math.max(h, EPS); grout = Math.max(grout, 0);
    stagger = Math.min(1, Math.max(0, stagger));
    if (def.axis === "columns") {
      layRows(def, transposed(outline(def, w, h)), miny, minx, maxy, maxx, h, w, grout, stagger,
        function (poly, col, row) { emit(transposed(poly), col, row); });
    } else {
      layRows(def, outline(def, w, h), minx, miny, maxx, maxy, w, h, grout, stagger, emit);
    }
  }

  root.TcCustomTile = {
    SHAPES: SHAPES, outline: outline, cells: cells, distance: distance, bounds: bounds,
    rowRises: function (def, w, h, grout, stagger) {
      var base = outline(def, w, h);
      return rowRises(def, base, turned(base, w, h), w, h, grout, stagger);
    }
  };
  if (typeof module !== "undefined" && module.exports) module.exports = root.TcCustomTile;
}(typeof window !== "undefined" ? window : this));
