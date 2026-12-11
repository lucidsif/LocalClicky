//
//  VisualStage3DEngine.swift
//  LocalBrainKit
//
//  Zero-dependency, 100% offline Canvas2D software 3D engine (`window.LC3D`)
//  embedded into VisualStageSandbox's offline HTML bootstrap alongside `window.LCInk`.
//  Supports interactive orbit/zoom/reset, Retina DPR scaling, depth-sorted
//  Painter's Algorithm rendering, Lambert + Blinn-Phong + rim lighting, depth fog,
//  shaded/sketchy/glass styles, dynamic mathematical surfaces, and virtual-time animation.
//

import Foundation

public enum VisualStage3DEngine {
    /// Inline JavaScript source defining `window.LC3D`.
    /// Must remain 100% offline with zero network URLs or external dependencies.
    public static let bootstrapScript: String = #"""
          (function() {
            var PALETTE = {
              blue: "#58a6ff",
              amber: "#ffc757",
              green: "#5ce0a8",
              coral: "#ff7e8a",
              violet: "#c49bff",
              white: "#e8edf5",
              slate: "#9fb0c7",
              bg: "#0d131e"
            };
            var FOG_RGB = [13, 19, 30];
            var RIM_RGB = [88, 166, 255];

            function clamp(v, lo, hi) {
              return v < lo ? lo : (v > hi ? hi : v);
            }

            function vec3(a, fallback) {
              if (Array.isArray(a) && a.length >= 3) {
                return [Number(a[0]) || 0, Number(a[1]) || 0, Number(a[2]) || 0];
              }
              if (a && typeof a === "object" && ("x" in a || "y" in a || "z" in a)) {
                return [Number(a.x) || 0, Number(a.y) || 0, Number(a.z) || 0];
              }
              return fallback ? fallback.slice() : [0, 0, 0];
            }

            function scale3(a) {
              if (typeof a === "number" && isFinite(a)) return [a, a, a];
              return vec3(a, [1, 1, 1]);
            }

            function sub3(a, b) { return [a[0] - b[0], a[1] - b[1], a[2] - b[2]]; }
            function add3(a, b) { return [a[0] + b[0], a[1] + b[1], a[2] + b[2]]; }
            function mul3(a, s) { return [a[0] * s, a[1] * s, a[2] * s]; }
            function dot3(a, b) { return a[0] * b[0] + a[1] * b[1] + a[2] * b[2]; }
            function cross3(a, b) {
              return [
                a[1] * b[2] - a[2] * b[1],
                a[2] * b[0] - a[0] * b[2],
                a[0] * b[1] - a[1] * b[0]
              ];
            }
            function len3(a) { return Math.sqrt(a[0] * a[0] + a[1] * a[1] + a[2] * a[2]); }
            function norm3(a) {
              var l = len3(a);
              return l > 1e-8 ? [a[0] / l, a[1] / l, a[2] / l] : [0, 1, 0];
            }

            function parseColor(c, fallback) {
              if (Array.isArray(c) && c.length >= 3) {
                return [c[0], c[1], c[2], c.length > 3 ? c[3] : 1];
              }
              var str = typeof c === "string" ? c.trim() : "";
              if (!str) str = fallback || PALETTE.blue;
              var lower = str.toLowerCase();
              if (PALETTE[lower]) str = PALETTE[lower];
              if (str.charAt(0) === "#") {
                var hex = str.slice(1);
                if (hex.length === 3) {
                  return [
                    parseInt(hex.charAt(0) + hex.charAt(0), 16) || 0,
                    parseInt(hex.charAt(1) + hex.charAt(1), 16) || 0,
                    parseInt(hex.charAt(2) + hex.charAt(2), 16) || 0,
                    1
                  ];
                }
                if (hex.length >= 6) {
                  return [
                    parseInt(hex.slice(0, 2), 16) || 0,
                    parseInt(hex.slice(2, 4), 16) || 0,
                    parseInt(hex.slice(4, 6), 16) || 0,
                    hex.length === 8 ? (parseInt(hex.slice(6, 8), 16) / 255) : 1
                  ];
                }
              }
              var m = /rgba?\(\s*([0-9.]+)\s*,\s*([0-9.]+)\s*,\s*([0-9.]+)(?:\s*,\s*([0-9.]+))?\s*\)/i.exec(str);
              if (m) {
                return [
                  Number(m[1]) || 0,
                  Number(m[2]) || 0,
                  Number(m[3]) || 0,
                  m[4] != null ? Number(m[4]) : 1
                ];
              }
              return [88, 166, 255, 1];
            }

            function rgbaStr(r, g, b, a) {
              return "rgba(" +
                Math.round(clamp(r, 0, 255)) + "," +
                Math.round(clamp(g, 0, 255)) + "," +
                Math.round(clamp(b, 0, 255)) + "," +
                (Math.round(clamp(a, 0, 1) * 1000) / 1000) + ")";
            }

            function heightGradientRGB(u) {
              var t = clamp(u, 0, 1);
              var stops = [
                [0.0, [111, 92, 224]],
                [0.28, [88, 166, 255]],
                [0.56, [92, 224, 168]],
                [0.80, [255, 199, 87]],
                [1.0, [255, 126, 138]]
              ];
              for (var i = 0; i < stops.length - 1; i++) {
                var s0 = stops[i], s1 = stops[i + 1];
                if (t >= s0[0] && t <= s1[0]) {
                  var k = (t - s0[0]) / Math.max(1e-6, s1[0] - s0[0]);
                  return [
                    s0[1][0] + (s1[1][0] - s0[1][0]) * k,
                    s0[1][1] + (s1[1][1] - s0[1][1]) * k,
                    s0[1][2] + (s1[1][2] - s0[1][2]) * k,
                    1
                  ];
                }
              }
              return [255, 126, 138, 1];
            }

            function hashSigned(seed) {
              var h = (seed * 374761393) | 0;
              h = ((h ^ (h >> 13)) * 1274126177) | 0;
              h = h ^ (h >> 16);
              return ((h >>> 0) / 4294967295) * 2 - 1;
            }

            function transformPoint(p, pos, rot, scl) {
              var x = p[0] * scl[0];
              var y = p[1] * scl[1];
              var z = p[2] * scl[2];
              var rx = rot[0], ry = rot[1], rz = rot[2];
              if (rx) {
                var cx = Math.cos(rx), sx = Math.sin(rx);
                var y1 = y * cx - z * sx;
                var z1 = y * sx + z * cx;
                y = y1; z = z1;
              }
              if (ry) {
                var cy = Math.cos(ry), sy = Math.sin(ry);
                var x2 = x * cy + z * sy;
                var z2 = -x * sy + z * cy;
                x = x2; z = z2;
              }
              if (rz) {
                var cz = Math.cos(rz), sz = Math.sin(rz);
                var x3 = x * cz - y * sz;
                var y3 = x * sz + y * cz;
                x = x3; y = y3;
              }
              return [x + pos[0], y + pos[1], z + pos[2]];
            }

            function buildCubeMesh(opts) {
              var size = opts.size != null ? Number(opts.size) : 1.6;
              var hx = (opts.width != null ? Number(opts.width) : size) * 0.5;
              var hy = (opts.height != null ? Number(opts.height) : size) * 0.5;
              var hz = (opts.depth != null ? Number(opts.depth) : size) * 0.5;
              var verts = [
                [-hx, -hy,  hz], [ hx, -hy,  hz], [ hx,  hy,  hz], [-hx,  hy,  hz],
                [-hx, -hy, -hz], [ hx, -hy, -hz], [ hx,  hy, -hz], [-hx,  hy, -hz]
              ];
              var faces = [
                [0, 1, 2, 3],
                [5, 4, 7, 6],
                [1, 5, 6, 2],
                [4, 0, 3, 7],
                [3, 2, 6, 7],
                [4, 5, 1, 0]
              ];
              return { verts: verts, faces: faces };
            }

            function buildSphereMesh(opts) {
              var r = opts.radius != null ? Number(opts.radius) : 1.0;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 16), 6, 40);
              var lonSteps = clamp(Math.round(opts.widthSegments != null ? Number(opts.widthSegments) : seg), 6, 48);
              var latSteps = clamp(Math.round(opts.heightSegments != null ? Number(opts.heightSegments) : Math.max(6, Math.round(seg * 0.75))), 4, 36);
              var verts = [];
              var faces = [];
              verts.push([0, r, 0]);
              for (var i = 1; i < latSteps; i++) {
                var phi = Math.PI * (i / latSteps);
                var sp = Math.sin(phi);
                var cp = Math.cos(phi);
                for (var j = 0; j < lonSteps; j++) {
                  var theta = Math.PI * 2 * (j / lonSteps);
                  verts.push([r * sp * Math.cos(theta), r * cp, r * sp * Math.sin(theta)]);
                }
              }
              var southIdx = verts.length;
              verts.push([0, -r, 0]);

              for (var j0 = 0; j0 < lonSteps; j0++) {
                var next0 = (j0 + 1) % lonSteps;
                faces.push([0, 1 + next0, 1 + j0]);
              }
              for (var i1 = 0; i1 < latSteps - 2; i1++) {
                var rowA = 1 + i1 * lonSteps;
                var rowB = 1 + (i1 + 1) * lonSteps;
                for (var j1 = 0; j1 < lonSteps; j1++) {
                  var nj1 = (j1 + 1) % lonSteps;
                  faces.push([rowA + j1, rowA + nj1, rowB + nj1, rowB + j1]);
                }
              }
              var lastRow = 1 + (latSteps - 2) * lonSteps;
              for (var j2 = 0; j2 < lonSteps; j2++) {
                var nj2 = (j2 + 1) % lonSteps;
                faces.push([lastRow + j2, lastRow + nj2, southIdx]);
              }
              return { verts: verts, faces: faces };
            }

            function buildCylinderMesh(opts) {
              var baseR = opts.radius != null ? Number(opts.radius) : 0.6;
              var rTop = opts.radiusTop != null ? Math.max(0, Number(opts.radiusTop)) : baseR;
              var rBot = opts.radiusBottom != null ? Math.max(0, Number(opts.radiusBottom)) : baseR;
              var h = opts.height != null ? Number(opts.height) : 1.8;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 20), 5, 48);
              var hy = h * 0.5;
              var verts = [];
              var faces = [];
              var topCenter = 0;
              verts.push([0, hy, 0]);
              var botCenter = 1;
              verts.push([0, -hy, 0]);
              var topStart = 2;
              for (var i = 0; i < seg; i++) {
                var a = Math.PI * 2 * (i / seg);
                verts.push([rTop * Math.cos(a), hy, rTop * Math.sin(a)]);
              }
              var botStart = topStart + seg;
              for (var k = 0; k < seg; k++) {
                var b = Math.PI * 2 * (k / seg);
                verts.push([rBot * Math.cos(b), -hy, rBot * Math.sin(b)]);
              }
              for (var j = 0; j < seg; j++) {
                var nj = (j + 1) % seg;
                if (rTop > 1e-5 && rBot > 1e-5) {
                  faces.push([topStart + j, topStart + nj, botStart + nj, botStart + j]);
                } else if (rTop <= 1e-5 && rBot > 1e-5) {
                  faces.push([topCenter, botStart + nj, botStart + j]);
                } else if (rBot <= 1e-5 && rTop > 1e-5) {
                  faces.push([topStart + j, topStart + nj, botCenter]);
                }
                if (rTop > 1e-5) {
                  faces.push([topCenter, topStart + nj, topStart + j]);
                }
                if (rBot > 1e-5) {
                  faces.push([botCenter, botStart + j, botStart + nj]);
                }
              }
              return { verts: verts, faces: faces };
            }

            function buildConeMesh(opts) {
              var r = opts.radius != null ? Number(opts.radius) : 0.7;
              var h = opts.height != null ? Number(opts.height) : 1.6;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 20), 5, 48);
              return buildCylinderMesh({ radiusTop: 0, radiusBottom: r, height: h, segments: seg });
            }

            function buildTorusMesh(opts) {
              var R = opts.radius != null ? Number(opts.radius) : 1.2;
              var r = opts.tube != null ? Number(opts.tube) : 0.38;
              var rSeg = clamp(Math.round(opts.radialSegments != null ? Number(opts.radialSegments) : 14), 6, 32);
              var tSeg = clamp(Math.round(opts.tubularSegments != null ? Number(opts.tubularSegments) : 24), 8, 48);
              var verts = [];
              var faces = [];
              for (var i = 0; i < tSeg; i++) {
                var u = Math.PI * 2 * (i / tSeg);
                var cu = Math.cos(u), su = Math.sin(u);
                for (var j = 0; j < rSeg; j++) {
                  var v = Math.PI * 2 * (j / rSeg);
                  var cv = Math.cos(v), sv = Math.sin(v);
                  var ring = R + r * cv;
                  verts.push([ring * cu, r * sv, ring * su]);
                }
              }
              for (var i2 = 0; i2 < tSeg; i2++) {
                var ni = (i2 + 1) % tSeg;
                for (var j2 = 0; j2 < rSeg; j2++) {
                  var nj = (j2 + 1) % rSeg;
                  var v00 = i2 * rSeg + j2;
                  var v01 = i2 * rSeg + nj;
                  var v11 = ni * rSeg + nj;
                  var v10 = ni * rSeg + j2;
                  faces.push([v00, v01, v11, v10]);
                }
              }
              return { verts: verts, faces: faces };
            }

            function buildPlaneMesh(opts) {
              var w = opts.width != null ? Number(opts.width) : 4.0;
              var d = opts.depth != null ? Number(opts.depth) : (opts.height != null ? Number(opts.height) : 4.0);
              var sub = clamp(Math.round(opts.subdivisions != null ? Number(opts.subdivisions) : 1), 1, 20);
              var verts = [];
              var faces = [];
              for (var iz = 0; iz <= sub; iz++) {
                var z = -d * 0.5 + d * (iz / sub);
                for (var ix = 0; ix <= sub; ix++) {
                  var x = -w * 0.5 + w * (ix / sub);
                  verts.push([x, 0, z]);
                }
              }
              var stride = sub + 1;
              for (var r = 0; r < sub; r++) {
                for (var c = 0; c < sub; c++) {
                  var a = r * stride + c;
                  var b = a + 1;
                  var cc = (r + 1) * stride + c + 1;
                  var dd = (r + 1) * stride + c;
                  faces.push([a, dd, cc, b]);
                }
              }
              return { verts: verts, faces: faces };
            }

            function buildOrientedConeWorld(tip, dir, length, radius, seg) {
              var u = norm3(dir);
              var ref = Math.abs(u[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0];
              var bx = norm3(cross3(u, ref));
              var by = cross3(u, bx);
              var baseCenter = sub3(tip, mul3(u, length));
              var verts = [tip, baseCenter];
              for (var i = 0; i < seg; i++) {
                var a = Math.PI * 2 * (i / seg);
                var ca = Math.cos(a) * radius;
                var sa = Math.sin(a) * radius;
                verts.push([
                  baseCenter[0] + bx[0] * ca + by[0] * sa,
                  baseCenter[1] + bx[1] * ca + by[1] * sa,
                  baseCenter[2] + bx[2] * ca + by[2] * sa
                ]);
              }
              var faces = [];
              for (var j = 0; j < seg; j++) {
                var nj = (j + 1) % seg;
                faces.push([0, 2 + j, 2 + nj]);
                faces.push([1, 2 + nj, 2 + j]);
              }
              return { verts: verts, faces: faces };
            }

            function attachHandleMethods(node, removeFn) {
              node.setPosition = function(x, y, z) {
                if (Array.isArray(x)) node.pos = vec3(x, node.pos);
                else node.pos = [Number(x) || 0, Number(y) || 0, Number(z) || 0];
                return node;
              };
              node.setRotation = function(rx, ry, rz) {
                if (Array.isArray(rx)) node.rot = vec3(rx, node.rot);
                else node.rot = [Number(rx) || 0, Number(ry) || 0, Number(rz) || 0];
                return node;
              };
              node.setScale = function(sx, sy, sz) {
                if (Array.isArray(sx)) node.scale = vec3(sx, node.scale);
                else if (sy == null) node.scale = scale3(Number(sx) || 1);
                else node.scale = [Number(sx) || 1, Number(sy) || 1, Number(sz) || 1];
                return node;
              };
              node.remove = function() {
                removeFn(node);
              };
              return node;
            }

            function createScene(canvasOrId, opts) {
              var o = opts || {};
              var canvas = typeof canvasOrId === "string"
                ? (typeof document !== "undefined" && document.getElementById ? document.getElementById(canvasOrId) : null)
                : canvasOrId;
              if (!canvas || typeof canvas.getContext !== "function") {
                throw new Error("LC3D.createScene requires a canvas element or valid canvas id");
              }
              var ctx = canvas.getContext("2d");

              var initialYaw = o.yaw != null ? Number(o.yaw) : 0.65;
              var initialPitch = clamp(o.pitch != null ? Number(o.pitch) : 0.42, -1.45, 1.45);
              var initialDistance = clamp(o.distance != null ? Number(o.distance) : 7.5, 2.2, 24);
              var initialTarget = vec3(o.target, [0, 0, 0]);
              var initialAutoRotate = o.autoRotate === false ? 0 : (o.autoRotate != null ? Number(o.autoRotate) : 0.35);

              var camera = {
                yaw: initialYaw,
                pitch: initialPitch,
                distance: initialDistance,
                fov: clamp(o.fov != null ? Number(o.fov) : 46, 15, 110),
                target: initialTarget.slice()
              };

              var sceneStyle = o.style || "shaded";
              var background = o.background != null ? o.background : "transparent";
              var dragOrbitEnabled = o.dragOrbit !== false;
              var zoomEnabled = o.zoom !== false;
              var fogEnabled = o.fog !== false;
              var autoRotateSpeed = initialAutoRotate;
              var autoRotatePausedByUser = false;

              var lightKey = norm3(vec3(o.lightDir, [0.55, 0.82, 0.60]));
              var lightRim = norm3([-0.62, 0.36, -0.70]);

              var nodes = [];
              var updateCallbacks = [];
              var nextNodeId = 1;
              var disposed = false;
              var rafId = 0;
              var lastT = 0;
              var hasLastT = false;
              var width = 640;
              var height = 360;
              var dpr = 1;
              var dragging = false;
              var lastPointerX = 0;
              var lastPointerY = 0;

              var scene = {
                canvas: canvas,
                camera: camera,
                lastFrameStats: { polygons: 0, strokes: 0, labels: 0, width: width, height: height }
              };

              function syncSize() {
                var cssW = (canvas.clientWidth && canvas.clientWidth > 0) ? canvas.clientWidth : (canvas.width || 640);
                var cssH = (canvas.clientHeight && canvas.clientHeight > 0) ? canvas.clientHeight : (canvas.height || 360);
                var nextDpr = clamp((typeof window !== "undefined" && window.devicePixelRatio) ? Number(window.devicePixelRatio) : 1, 1, 3);
                width = Math.max(1, cssW);
                height = Math.max(1, cssH);
                dpr = nextDpr;
                var targetW = Math.round(width * dpr);
                var targetH = Math.round(height * dpr);
                if (canvas.width !== targetW || canvas.height !== targetH) {
                  canvas.width = targetW;
                  canvas.height = targetH;
                }
              }

              function removeNode(node) {
                var idx = nodes.indexOf(node);
                if (idx >= 0) nodes.splice(idx, 1);
              }

              function makeBaseNode(type, optsIn, defaults) {
                var cfg = optsIn || {};
                var node = {
                  id: nextNodeId++,
                  type: type,
                  pos: vec3(cfg.pos, defaults.pos || [0, 0, 0]),
                  rot: vec3(cfg.rot, defaults.rot || [0, 0, 0]),
                  scale: scale3(cfg.scale != null ? cfg.scale : (defaults.scale || [1, 1, 1])),
                  color: cfg.color != null ? cfg.color : (defaults.color || PALETTE.blue),
                  opacity: cfg.opacity != null ? clamp(Number(cfg.opacity), 0, 1) : (defaults.opacity != null ? defaults.opacity : 1),
                  visible: cfg.visible !== false,
                  wireframe: !!cfg.wireframe,
                  doubleSided: cfg.doubleSided != null ? !!cfg.doubleSided : !!defaults.doubleSided,
                  style: cfg.style || null
                };
                return attachHandleMethods(node, removeNode);
              }

              scene.addCube = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.blue });
                node.mesh = buildCubeMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addSphere = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.blue });
                node.mesh = buildSphereMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addCylinder = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.green });
                node.mesh = buildCylinderMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addCone = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.amber });
                node.mesh = buildConeMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addTorus = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.violet });
                node.mesh = buildTorusMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addPlane = function(cfg) {
                var node = makeBaseNode("mesh", cfg, { color: PALETTE.blue, opacity: 0.35, doubleSided: true });
                node.mesh = buildPlaneMesh(cfg || {});
                nodes.push(node);
                return node;
              };

              scene.addGrid = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("grid", c, { color: "rgba(159,176,199,0.22)", opacity: 1 });
                node.size = c.size != null ? Number(c.size) : 6;
                node.divisions = clamp(Math.round(c.divisions != null ? Number(c.divisions) : 12), 2, 40);
                node.y = c.y != null ? Number(c.y) : 0;
                node.accentColor = c.accentColor || "rgba(159,176,199,0.42)";
                nodes.push(node);
                return node;
              };

              scene.addAxes = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("axes", c, { color: PALETTE.white, opacity: 1 });
                node.length = c.length != null ? Number(c.length) : 3.0;
                node.labels = c.labels === false ? null : (Array.isArray(c.labels) ? c.labels : ["X", "Y", "Z"]);
                node.showNegative = !!c.showNegative;
                nodes.push(node);
                return node;
              };

              scene.addVector = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("vector", c, { color: PALETTE.amber, opacity: 1 });
                node.from = vec3(c.from, [0, 0, 0]);
                node.to = vec3(c.to, [1, 1, 0]);
                node.label = c.label != null ? String(c.label) : "";
                node.radius = c.radius != null ? Number(c.radius) : 0.06;
                node.width = c.width != null ? Number(c.width) : 2.6;
                node.headLength = c.headLength != null ? Number(c.headLength) : null;
                node.headRadius = c.headRadius != null ? Number(c.headRadius) : null;
                node.setEndpoints = function(fromPt, toPt) {
                  node.from = vec3(fromPt, node.from);
                  node.to = vec3(toPt, node.to);
                  return node;
                };
                nodes.push(node);
                return node;
              };

              scene.addCurve3D = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("curve3d", c, { color: PALETTE.blue, opacity: 1 });
                node.points = Array.isArray(c.points) ? c.points.map(function(pt) { return vec3(pt); }) : [];
                node.fn = typeof c.fn === "function" ? c.fn : null;
                node.segments = clamp(Math.round(c.segments != null ? Number(c.segments) : 64), 4, 240);
                node.width = c.width != null ? Number(c.width) : 2.2;
                node.closed = !!c.closed;
                node.dashed = !!c.dashed;
                node.setPoints = function(pts) {
                  node.points = Array.isArray(pts) ? pts.map(function(pt) { return vec3(pt); }) : [];
                  return node;
                };
                nodes.push(node);
                return node;
              };

              scene.addSurface = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("surface", c, {
                  color: PALETTE.blue,
                  opacity: 0.92,
                  doubleSided: true
                });
                node.fn = typeof c.fn === "function" ? c.fn : function(x, z) { return 0; };
                node.xRange = Array.isArray(c.xRange) && c.xRange.length >= 2 ? [Number(c.xRange[0]), Number(c.xRange[1])] : [-2.5, 2.5];
                node.zRange = Array.isArray(c.zRange) && c.zRange.length >= 2 ? [Number(c.zRange[0]), Number(c.zRange[1])] : [-2.5, 2.5];
                var baseSteps = clamp(Math.round(c.steps != null ? Number(c.steps) : 18), 4, 40);
                node.xSteps = clamp(Math.round(c.xSteps != null ? Number(c.xSteps) : baseSteps), 4, 40);
                node.zSteps = clamp(Math.round(c.zSteps != null ? Number(c.zSteps) : baseSteps), 4, 40);
                node.colorMode = c.colorMode || "height";
                node.wireframe = c.wireframe !== undefined ? !!c.wireframe : true;
                node.animated = c.animated != null ? !!c.animated : (node.fn.length >= 3);
                node._cachedGrid = null;
                node._cachedTime = NaN;
                node.update = function(t) {
                  node._cachedTime = NaN;
                  evaluateSurface(node, t || 0);
                  return node;
                };
                nodes.push(node);
                return node;
              };

              scene.addLabel3D = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("label3d", c, { color: PALETTE.white, opacity: 1 });
                node.text = c.text != null ? String(c.text) : "";
                node.background = c.background || "rgba(13,19,30,0.84)";
                node.borderColor = c.borderColor || null;
                node.fontSize = c.fontSize != null ? Number(c.fontSize) : 11.5;
                node.offset = Array.isArray(c.offset) && c.offset.length >= 2 ? [Number(c.offset[0]) || 0, Number(c.offset[1]) || 0] : [0, -10];
                nodes.push(node);
                return node;
              };

              scene.setTarget = function(x, y, z) {
                camera.target = Array.isArray(x) ? vec3(x, camera.target) : [Number(x) || 0, Number(y) || 0, Number(z) || 0];
                return scene;
              };

              scene.setCamera = function(cfg) {
                var c = cfg || {};
                if (c.yaw != null) camera.yaw = Number(c.yaw);
                if (c.pitch != null) camera.pitch = clamp(Number(c.pitch), -1.45, 1.45);
                if (c.distance != null) camera.distance = clamp(Number(c.distance), 2.2, 24);
                if (c.fov != null) camera.fov = clamp(Number(c.fov), 15, 110);
                if (c.target != null) camera.target = vec3(c.target, camera.target);
                return scene;
              };

              scene.getCamera = function() {
                return {
                  yaw: camera.yaw,
                  pitch: camera.pitch,
                  distance: camera.distance,
                  fov: camera.fov,
                  target: camera.target.slice()
                };
              };

              scene.resetCamera = function() {
                camera.yaw = initialYaw;
                camera.pitch = initialPitch;
                camera.distance = initialDistance;
                camera.target = initialTarget.slice();
                autoRotatePausedByUser = false;
                scene.renderFrame(lastT);
                return scene;
              };

              scene.onUpdate = function(fn) {
                if (typeof fn === "function") updateCallbacks.push(fn);
                return scene;
              };

              scene.remove = function(node) {
                removeNode(node);
                return scene;
              };

              scene.clear = function() {
                nodes.length = 0;
                return scene;
              };

              function evaluateSurface(node, t) {
                if (node._cachedGrid && !node.animated && !isNaN(node._cachedTime)) {
                  return node._cachedGrid;
                }
                if (node._cachedGrid && node._cachedTime === t) {
                  return node._cachedGrid;
                }
                var xs = node.xSteps;
                var zs = node.zSteps;
                var x0 = node.xRange[0], x1 = node.xRange[1];
                var z0 = node.zRange[0], z1 = node.zRange[1];
                var verts = [];
                var ys = [];
                var minY = Infinity;
                var maxY = -Infinity;
                for (var iz = 0; iz <= zs; iz++) {
                  var z = z0 + (z1 - z0) * (iz / zs);
                  for (var ix = 0; ix <= xs; ix++) {
                    var x = x0 + (x1 - x0) * (ix / xs);
                    var y = 0;
                    try {
                      y = Number(node.fn(x, z, t));
                      if (!isFinite(y)) y = 0;
                    } catch (_) {
                      y = 0;
                    }
                    if (y < minY) minY = y;
                    if (y > maxY) maxY = y;
                    verts.push([x, y, z]);
                    ys.push(y);
                  }
                }
                var stride = xs + 1;
                var faces = [];
                var faceHeights = [];
                var span = Math.max(1e-5, maxY - minY);
                for (var r = 0; r < zs; r++) {
                  for (var c = 0; c < xs; c++) {
                    var a = r * stride + c;
                    var b = a + 1;
                    var cc = (r + 1) * stride + c + 1;
                    var dd = (r + 1) * stride + c;
                    faces.push([a, dd, cc, b]);
                    var avgY = (ys[a] + ys[b] + ys[cc] + ys[dd]) * 0.25;
                    faceHeights.push((avgY - minY) / span);
                  }
                }
                node._cachedGrid = { verts: verts, faces: faces, faceHeights: faceHeights };
                node._cachedTime = t;
                return node._cachedGrid;
              }

              function buildCameraFrame() {
                var cp = Math.cos(camera.pitch);
                var sp = Math.sin(camera.pitch);
                var cy = Math.cos(camera.yaw);
                var sy = Math.sin(camera.yaw);
                var eye = [
                  camera.target[0] + camera.distance * cp * sy,
                  camera.target[1] + camera.distance * sp,
                  camera.target[2] + camera.distance * cp * cy
                ];
                var forward = norm3(sub3(camera.target, eye));
                var right = norm3(cross3(forward, [0, 1, 0]));
                var up = cross3(right, forward);
                var focal = (height * 0.5) / Math.tan((camera.fov * Math.PI / 180) * 0.5);
                return {
                  eye: eye,
                  forward: forward,
                  right: right,
                  up: up,
                  focal: focal,
                  cx: width * 0.5,
                  cy: height * 0.5
                };
              }

              function projectPoint(worldPt, cam) {
                var d = sub3(worldPt, cam.eye);
                var vz = dot3(d, cam.forward);
                if (vz < 0.15) return null;
                var vx = dot3(d, cam.right);
                var vy = dot3(d, cam.up);
                var inv = cam.focal / vz;
                return [cam.cx + vx * inv, cam.cy - vy * inv, vz];
              }

              function shadeColor(baseRGB, normal, worldCenter, cam, style, opacity) {
                var viewDir = norm3(sub3(cam.eye, worldCenter));
                var nd = dot3(normal, viewDir);
                var n = nd < 0 ? [-normal[0], -normal[1], -normal[2]] : normal;
                var diff = Math.max(0, dot3(n, lightKey));
                var rim = Math.max(0, dot3(n, lightRim));
                var halfV = norm3(add3(lightKey, viewDir));
                var spec = Math.pow(Math.max(0, dot3(n, halfV)), 26) * (style === "glass" ? 0.55 : 0.24);
                var light = 0.28 + diff * 0.72;
                var r = baseRGB[0] * light + RIM_RGB[0] * rim * 0.22 + 255 * spec;
                var g = baseRGB[1] * light + RIM_RGB[1] * rim * 0.22 + 255 * spec;
                var b = baseRGB[2] * light + RIM_RGB[2] * rim * 0.22 + 255 * spec;

                if (fogEnabled) {
                  var d = len3(sub3(worldCenter, cam.eye));
                  var fogK = clamp((d - camera.distance * 0.65) / (camera.distance * 2.4), 0, 0.42);
                  r = r + (FOG_RGB[0] - r) * fogK;
                  g = g + (FOG_RGB[1] - g) * fogK;
                  b = b + (FOG_RGB[2] - b) * fogK;
                }

                var alpha = opacity * (baseRGB[3] != null ? baseRGB[3] : 1);
                if (style === "glass") alpha *= 0.36;
                else if (style === "sketchy") alpha *= 0.82;
                return rgbaStr(r, g, b, alpha);
              }

              function strokeSketchySegment(p1, p2, seed) {
                var dx = p2[0] - p1[0];
                var dy = p2[1] - p1[1];
                var segLen = Math.sqrt(dx * dx + dy * dy);
                if (segLen < 0.5) return;
                var nx = -dy / segLen;
                var ny = dx / segLen;
                var amp = Math.min(2.2, segLen * 0.045);
                var bow1 = hashSigned(seed) * amp;
                var bow2 = hashSigned(seed + 17) * amp * 1.15;
                var mx = (p1[0] + p2[0]) * 0.5;
                var my = (p1[1] + p2[1]) * 0.5;

                ctx.beginPath();
                ctx.moveTo(p1[0], p1[1]);
                ctx.quadraticCurveTo(mx + nx * bow1, my + ny * bow1, p2[0], p2[1]);
                ctx.stroke();

                ctx.beginPath();
                ctx.moveTo(p1[0] + hashSigned(seed + 3) * 0.8, p1[1] + hashSigned(seed + 5) * 0.8);
                ctx.quadraticCurveTo(mx + nx * bow2, my + ny * bow2, p2[0] + hashSigned(seed + 7) * 0.8, p2[1] + hashSigned(seed + 9) * 0.8);
                ctx.stroke();
              }

              function pushMeshItems(drawList, worldVerts, faces, faceColors, node, cam, styleOverride) {
                var style = styleOverride || node.style || sceneStyle;
                var isGlass = style === "glass";
                var doubleSided = node.doubleSided || isGlass || node.wireframe;
                var defaultRGB = parseColor(node.color, PALETTE.blue);

                for (var fi = 0; fi < faces.length; fi++) {
                  var f = faces[fi];
                  var wpts = [];
                  var ppts = [];
                  var zSum = 0;
                  var clipped = false;
                  for (var k = 0; k < f.length; k++) {
                    var wp = worldVerts[f[k]];
                    var pp = projectPoint(wp, cam);
                    if (!pp) { clipped = true; break; }
                    wpts.push(wp);
                    ppts.push(pp);
                    zSum += pp[2];
                  }
                  if (clipped || wpts.length < 3) continue;

                  var e1 = sub3(wpts[1], wpts[0]);
                  var e2 = sub3(wpts[2], wpts[0]);
                  var rawN = cross3(e1, e2);
                  var nLen = len3(rawN);
                  if (nLen < 1e-8) continue;
                  var normal = [rawN[0] / nLen, rawN[1] / nLen, rawN[2] / nLen];

                  var cx = 0, cy = 0, cz = 0;
                  for (var m = 0; m < wpts.length; m++) {
                    cx += wpts[m][0]; cy += wpts[m][1]; cz += wpts[m][2];
                  }
                  var invLen = 1 / wpts.length;
                  var center = [cx * invLen, cy * invLen, cz * invLen];

                  if (!doubleSided) {
                    var toEye = sub3(cam.eye, center);
                    if (dot3(normal, toEye) <= 0) continue;
                  }

                  var rgb = faceColors ? faceColors[fi] : defaultRGB;
                  var fillStyle = node.wireframe && !isGlass
                    ? null
                    : shadeColor(rgb, normal, center, cam, style, node.opacity);
                  var edgeAlpha = node.wireframe
                    ? clamp(node.opacity * 0.85, 0.2, 1)
                    : (isGlass ? clamp(node.opacity * 0.65, 0.18, 0.85) : (style === "sketchy" ? clamp(node.opacity * 0.78, 0.2, 0.9) : 0.14 * node.opacity));
                  var strokeStyle = (node.wireframe || isGlass || style === "sketchy")
                    ? rgbaStr(rgb[0] * 1.15, rgb[1] * 1.15, rgb[2] * 1.15, edgeAlpha)
                    : rgbaStr(232, 237, 245, edgeAlpha);

                  drawList.push({
                    kind: "poly",
                    depth: zSum / ppts.length,
                    pts: ppts,
                    fill: fillStyle,
                    stroke: strokeStyle,
                    lineWidth: style === "sketchy" ? 1.15 : (node.wireframe ? 1.05 : 0.75),
                    style: style,
                    seed: node.id * 997 + fi * 31
                  });
                }
              }

              function pushLineItem(drawList, wp0, wp1, colorStr, lineWidth, dashed, cam, seed, style) {
                var p0 = projectPoint(wp0, cam);
                var p1 = projectPoint(wp1, cam);
                if (!p0 || !p1) return;
                drawList.push({
                  kind: "line",
                  depth: (p0[2] + p1[2]) * 0.5,
                  p0: p0,
                  p1: p1,
                  stroke: colorStr,
                  lineWidth: lineWidth,
                  dashed: !!dashed,
                  style: style || "shaded",
                  seed: seed || 1
                });
              }

              function pushLabelItem(drawList, wp, text, colorStr, bgStr, borderStr, fontSize, offset, cam) {
                if (!text) return;
                var pp = projectPoint(wp, cam);
                if (!pp) return;
                drawList.push({
                  kind: "label",
                  depth: pp[2] - 0.08,
                  x: pp[0] + (offset ? offset[0] : 0),
                  y: pp[1] + (offset ? offset[1] : 0),
                  text: text,
                  color: colorStr,
                  background: bgStr,
                  borderColor: borderStr,
                  fontSize: fontSize || 11.5
                });
              }

              scene.renderFrame = function(tSeconds) {
                if (disposed) return scene.lastFrameStats;
                var t = (tSeconds != null && isFinite(Number(tSeconds))) ? Number(tSeconds) : lastT;
                lastT = t;

                syncSize();
                if (typeof ctx.setTransform === "function") {
                  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
                }
                if (background === "transparent") {
                  ctx.clearRect(0, 0, width, height);
                } else {
                  ctx.fillStyle = background;
                  ctx.fillRect(0, 0, width, height);
                }

                var cam = buildCameraFrame();
                var drawList = [];

                for (var ni = 0; ni < nodes.length; ni++) {
                  var node = nodes[ni];
                  if (!node.visible) continue;

                  if (node.type === "mesh") {
                    var wVerts = [];
                    var srcVerts = node.mesh.verts;
                    for (var vi = 0; vi < srcVerts.length; vi++) {
                      wVerts.push(transformPoint(srcVerts[vi], node.pos, node.rot, node.scale));
                    }
                    pushMeshItems(drawList, wVerts, node.mesh.faces, null, node, cam, null);
                  } else if (node.type === "surface") {
                    var surf = evaluateSurface(node, t);
                    var swVerts = [];
                    for (var svi = 0; svi < surf.verts.length; svi++) {
                      swVerts.push(transformPoint(surf.verts[svi], node.pos, node.rot, node.scale));
                    }
                    var faceColors = null;
                    if (node.colorMode === "height") {
                      faceColors = [];
                      for (var sfi = 0; sfi < surf.faceHeights.length; sfi++) {
                        faceColors.push(heightGradientRGB(surf.faceHeights[sfi]));
                      }
                    }
                    var prevWire = node.wireframe;
                    // For surfaces, render filled height/solid quads AND subtle grid wireframe if requested
                    node.wireframe = false;
                    pushMeshItems(drawList, swVerts, surf.faces, faceColors, node, cam, null);
                    node.wireframe = prevWire;
                    if (node.wireframe) {
                      for (var wfi = 0; wfi < surf.faces.length; wfi++) {
                        var wf = surf.faces[wfi];
                        pushLineItem(drawList, swVerts[wf[0]], swVerts[wf[1]], "rgba(232,237,245,0.16)", 0.7, false, cam, wfi, "shaded");
                        pushLineItem(drawList, swVerts[wf[1]], swVerts[wf[2]], "rgba(232,237,245,0.16)", 0.7, false, cam, wfi + 1, "shaded");
                      }
                    }
                  } else if (node.type === "grid") {
                    var half = node.size * 0.5;
                    var divs = node.divisions;
                    var step = node.size / divs;
                    var gy = node.y;
                    for (var gi = 0; gi <= divs; gi++) {
                      var coord = -half + gi * step;
                      var isAxis = Math.abs(coord) < 1e-5;
                      var gCol = isAxis ? node.accentColor : node.color;
                      var gW = isAxis ? 1.25 : 0.85;
                      var subSegs = Math.min(divs, 8);
                      for (var gs = 0; gs < subSegs; gs++) {
                        var t0 = -half + node.size * (gs / subSegs);
                        var t1 = -half + node.size * ((gs + 1) / subSegs);
                        var a0 = transformPoint([coord, gy, t0], node.pos, node.rot, node.scale);
                        var a1 = transformPoint([coord, gy, t1], node.pos, node.rot, node.scale);
                        pushLineItem(drawList, a0, a1, gCol, gW, false, cam, gi * 13 + gs, "shaded");
                        var b0 = transformPoint([t0, gy, coord], node.pos, node.rot, node.scale);
                        var b1 = transformPoint([t1, gy, coord], node.pos, node.rot, node.scale);
                        pushLineItem(drawList, b0, b1, gCol, gW, false, cam, gi * 29 + gs, "shaded");
                      }
                    }
                  } else if (node.type === "axes") {
                    var axisDefs = [
                      { dir: [1, 0, 0], color: PALETTE.coral, label: node.labels ? node.labels[0] : null },
                      { dir: [0, 1, 0], color: PALETTE.green, label: node.labels ? node.labels[1] : null },
                      { dir: [0, 0, 1], color: PALETTE.blue, label: node.labels ? node.labels[2] : null }
                    ];
                    var alen = node.length;
                    var origin = transformPoint([0, 0, 0], node.pos, node.rot, node.scale);
                    for (var ai = 0; ai < axisDefs.length; ai++) {
                      var ad = axisDefs[ai];
                      var tip = transformPoint(mul3(ad.dir, alen), node.pos, node.rot, node.scale);
                      var startPt = node.showNegative
                        ? transformPoint(mul3(ad.dir, -alen), node.pos, node.rot, node.scale)
                        : origin;
                      var headLen = Math.min(0.28, alen * 0.14);
                      var shaftEnd = sub3(tip, mul3(norm3(sub3(tip, origin)), headLen * 0.7));
                      pushLineItem(drawList, startPt, shaftEnd, ad.color, 2.0, false, cam, ai + 1, node.style || sceneStyle);
                      var cone = buildOrientedConeWorld(tip, sub3(tip, origin), headLen, headLen * 0.38, 10);
                      pushMeshItems(drawList, cone.verts, cone.faces, null, {
                        id: node.id * 10 + ai,
                        color: ad.color,
                        opacity: node.opacity,
                        wireframe: false,
                        doubleSided: false,
                        style: "shaded"
                      }, cam, "shaded");
                      if (ad.label) {
                        var labelPos = add3(tip, mul3(norm3(sub3(tip, origin)), 0.25));
                        pushLabelItem(drawList, labelPos, ad.label, ad.color, "rgba(13,19,30,0.86)", ad.color, 11, [0, 0], cam);
                      }
                    }
                  } else if (node.type === "vector") {
                    var vFrom = transformPoint(node.from, node.pos, node.rot, node.scale);
                    var vTo = transformPoint(node.to, node.pos, node.rot, node.scale);
                    var vDelta = sub3(vTo, vFrom);
                    var vLen = len3(vDelta);
                    if (vLen > 1e-5) {
                      var vDir = mul3(vDelta, 1 / vLen);
                      var hLen = node.headLength != null ? node.headLength : clamp(vLen * 0.18, 0.16, 0.36);
                      var hRad = node.headRadius != null ? node.headRadius : Math.max(node.radius * 1.9, hLen * 0.36);
                      var vShaftEnd = sub3(vTo, mul3(vDir, hLen * 0.75));
                      var vRgb = parseColor(node.color, PALETTE.amber);
                      var vColStr = rgbaStr(vRgb[0], vRgb[1], vRgb[2], node.opacity);
                      pushLineItem(drawList, vFrom, vShaftEnd, vColStr, node.width, false, cam, node.id, node.style || sceneStyle);
                      var vCone = buildOrientedConeWorld(vTo, vDir, hLen, hRad, 12);
                      pushMeshItems(drawList, vCone.verts, vCone.faces, null, {
                        id: node.id,
                        color: node.color,
                        opacity: node.opacity,
                        wireframe: false,
                        doubleSided: false,
                        style: "shaded"
                      }, cam, "shaded");
                      if (node.label) {
                        var vLabelPt = add3(vTo, mul3(vDir, 0.24));
                        pushLabelItem(drawList, vLabelPt, node.label, vColStr, "rgba(13,19,30,0.86)", vColStr, 11.5, [0, -6], cam);
                      }
                    }
                  } else if (node.type === "curve3d") {
                    var cPts = [];
                    if (node.fn) {
                      for (var ci = 0; ci <= node.segments; ci++) {
                        var u = ci / node.segments;
                        try {
                          var pt = node.fn(u, t);
                          if (pt) cPts.push(vec3(pt));
                        } catch (_) {}
                      }
                    } else {
                      cPts = node.points;
                    }
                    if (cPts.length >= 2) {
                      var cRgb = parseColor(node.color, PALETTE.blue);
                      var cCol = rgbaStr(cRgb[0], cRgb[1], cRgb[2], node.opacity);
                      var count = node.closed ? cPts.length : cPts.length - 1;
                      for (var si = 0; si < count; si++) {
                        var pA = transformPoint(cPts[si], node.pos, node.rot, node.scale);
                        var pB = transformPoint(cPts[(si + 1) % cPts.length], node.pos, node.rot, node.scale);
                        pushLineItem(drawList, pA, pB, cCol, node.width, node.dashed, cam, node.id * 101 + si, node.style || sceneStyle);
                      }
                    }
                  } else if (node.type === "label3d") {
                    var lp = transformPoint([0, 0, 0], node.pos, node.rot, node.scale);
                    var lRgb = parseColor(node.color, PALETTE.white);
                    var lCol = rgbaStr(lRgb[0], lRgb[1], lRgb[2], node.opacity);
                    var bCol = node.borderColor || rgbaStr(lRgb[0], lRgb[1], lRgb[2], 0.42 * node.opacity);
                    pushLabelItem(drawList, lp, node.text, lCol, node.background, bCol, node.fontSize, node.offset, cam);
                  }
                }

                drawList.sort(function(a, b) {
                  return b.depth - a.depth;
                });

                var polyCount = 0;
                var strokeCount = 0;
                var labelCount = 0;

                ctx.lineCap = "round";
                ctx.lineJoin = "round";

                for (var di = 0; di < drawList.length; di++) {
                  var item = drawList[di];
                  if (item.kind === "poly") {
                    polyCount++;
                    var pts = item.pts;
                    ctx.beginPath();
                    ctx.moveTo(pts[0][0], pts[0][1]);
                    for (var pi = 1; pi < pts.length; pi++) {
                      ctx.lineTo(pts[pi][0], pts[pi][1]);
                    }
                    ctx.closePath();
                    if (item.fill) {
                      ctx.fillStyle = item.fill;
                      ctx.fill();
                    }
                    if (item.stroke) {
                      ctx.strokeStyle = item.stroke;
                      ctx.lineWidth = item.lineWidth;
                      if (item.style === "sketchy") {
                        for (var ei = 0; ei < pts.length; ei++) {
                          strokeSketchySegment(pts[ei], pts[(ei + 1) % pts.length], item.seed + ei * 13);
                          strokeCount++;
                        }
                      } else {
                        ctx.stroke();
                        strokeCount++;
                      }
                    }
                  } else if (item.kind === "line") {
                    strokeCount++;
                    ctx.strokeStyle = item.stroke;
                    ctx.lineWidth = item.lineWidth;
                    if (typeof ctx.setLineDash === "function") {
                      ctx.setLineDash(item.dashed ? [5, 4] : []);
                    }
                    if (item.style === "sketchy") {
                      strokeSketchySegment(item.p0, item.p1, item.seed);
                    } else {
                      ctx.beginPath();
                      ctx.moveTo(item.p0[0], item.p0[1]);
                      ctx.lineTo(item.p1[0], item.p1[1]);
                      ctx.stroke();
                    }
                    if (item.dashed && typeof ctx.setLineDash === "function") {
                      ctx.setLineDash([]);
                    }
                  } else if (item.kind === "label") {
                    labelCount++;
                    var fs = item.fontSize;
                    ctx.font = "600 " + fs + "px -apple-system, BlinkMacSystemFont, system-ui, sans-serif";
                    var metrics = typeof ctx.measureText === "function" ? ctx.measureText(item.text) : { width: item.text.length * fs * 0.6 };
                    var tw = (metrics && isFinite(metrics.width)) ? metrics.width : (item.text.length * fs * 0.6);
                    var padX = 7;
                    var bw = tw + padX * 2;
                    var bh = fs + 8;
                    var bx = item.x - bw * 0.5;
                    var by = item.y - bh * 0.5;
                    var r = bh * 0.5;

                    ctx.beginPath();
                    ctx.moveTo(bx + r, by);
                    ctx.lineTo(bx + bw - r, by);
                    ctx.arcTo(bx + bw, by, bx + bw, by + r, r);
                    ctx.arcTo(bx + bw, by + bh, bx + bw - r, by + bh, r);
                    ctx.lineTo(bx + r, by + bh);
                    ctx.arcTo(bx, by + bh, bx, by + bh - r, r);
                    ctx.arcTo(bx, by, bx + r, by, r);
                    ctx.closePath();

                    ctx.fillStyle = item.background;
                    ctx.fill();
                    if (item.borderColor) {
                      ctx.strokeStyle = item.borderColor;
                      ctx.lineWidth = 1;
                      ctx.stroke();
                    }
                    ctx.fillStyle = item.color;
                    ctx.textAlign = "center";
                    ctx.textBaseline = "middle";
                    ctx.fillText(item.text, item.x, item.y + 0.5);
                  }
                }

                scene.lastFrameStats = {
                  polygons: polyCount,
                  strokes: strokeCount,
                  labels: labelCount,
                  width: width,
                  height: height
                };
                return scene.lastFrameStats;
              };

              function onPointerDown(e) {
                if (!dragOrbitEnabled) return;
                dragging = true;
                autoRotatePausedByUser = true;
                lastPointerX = e.clientX || 0;
                lastPointerY = e.clientY || 0;
                if (canvas.style) canvas.style.cursor = "grabbing";
                if (e.pointerId != null && typeof canvas.setPointerCapture === "function") {
                  try { canvas.setPointerCapture(e.pointerId); } catch (_) {}
                }
              }

              function onPointerMove(e) {
                if (!dragging || !dragOrbitEnabled) return;
                var x = e.clientX || 0;
                var y = e.clientY || 0;
                var dx = x - lastPointerX;
                var dy = y - lastPointerY;
                lastPointerX = x;
                lastPointerY = y;
                camera.yaw -= dx * 0.0085;
                camera.pitch = clamp(camera.pitch + dy * 0.0075, -1.45, 1.45);
                scene.renderFrame(lastT);
              }

              function onPointerUp(e) {
                if (!dragging) return;
                dragging = false;
                if (canvas.style) canvas.style.cursor = dragOrbitEnabled ? "grab" : "default";
                if (e && e.pointerId != null && typeof canvas.releasePointerCapture === "function") {
                  try { canvas.releasePointerCapture(e.pointerId); } catch (_) {}
                }
              }

              function onWheel(e) {
                if (!zoomEnabled) return;
                if (typeof e.preventDefault === "function") e.preventDefault();
                var dy = Number(e.deltaY) || 0;
                camera.distance = clamp(camera.distance * Math.exp(dy * 0.0012), 2.2, 24);
                scene.renderFrame(lastT);
              }

              function onDblClick() {
                scene.resetCamera();
              }

              if (canvas.style && dragOrbitEnabled) {
                canvas.style.cursor = "grab";
                canvas.style.touchAction = "none";
              }

              var cleanupFns = [];
              function listen(target, type, handler, listenerOpts) {
                if (!target || typeof target.addEventListener !== "function") return;
                target.addEventListener(type, handler, listenerOpts);
                cleanupFns.push(function() {
                  if (typeof target.removeEventListener === "function") {
                    target.removeEventListener(type, handler, listenerOpts);
                  }
                });
              }

              if (dragOrbitEnabled) {
                listen(canvas, "pointerdown", onPointerDown);
                listen(canvas, "pointermove", onPointerMove);
                listen(canvas, "pointerup", onPointerUp);
                listen(canvas, "pointercancel", onPointerUp);
                if (typeof window !== "undefined") {
                  listen(window, "pointermove", onPointerMove);
                  listen(window, "pointerup", onPointerUp);
                  listen(window, "pointercancel", onPointerUp);
                }
              }
              if (zoomEnabled) {
                listen(canvas, "wheel", onWheel, { passive: false });
              }
              listen(canvas, "dblclick", onDblClick);

              var resizeObs = null;
              if (typeof ResizeObserver !== "undefined") {
                try {
                  resizeObs = new ResizeObserver(function() {
                    syncSize();
                    scene.renderFrame(lastT);
                  });
                  resizeObs.observe(canvas);
                } catch (_) {}
              } else if (typeof window !== "undefined") {
                listen(window, "resize", function() {
                  syncSize();
                  scene.renderFrame(lastT);
                });
              }

              if (typeof window !== "undefined" && window.__lcControl && typeof window.__lcControl._registerResetCamera === "function") {
                window.__lcControl._registerResetCamera(function() {
                  if (!disposed) scene.resetCamera();
                });
              }

              function loop(virtualMs) {
                if (disposed) return;
                var t = (Number(virtualMs) || 0) * 0.001;
                var dt = hasLastT ? Math.max(0, Math.min(t - lastT, 0.1)) : 0;
                hasLastT = true;
                if (autoRotateSpeed && !autoRotatePausedByUser && !dragging) {
                  camera.yaw += autoRotateSpeed * dt;
                }
                for (var i = 0; i < updateCallbacks.length; i++) {
                  try {
                    updateCallbacks[i](t, dt);
                  } catch (err) {
                    if (typeof console !== "undefined" && console.error) console.error(err);
                  }
                }
                scene.renderFrame(t);
                if (typeof window !== "undefined" && typeof window.requestAnimationFrame === "function") {
                  rafId = window.requestAnimationFrame(loop);
                }
              }

              scene.dispose = function() {
                disposed = true;
                if (rafId && typeof window !== "undefined" && typeof window.cancelAnimationFrame === "function") {
                  window.cancelAnimationFrame(rafId);
                }
                if (resizeObs && typeof resizeObs.disconnect === "function") {
                  resizeObs.disconnect();
                }
                for (var i = 0; i < cleanupFns.length; i++) cleanupFns[i]();
                cleanupFns.length = 0;
              };

              // Paint initial static frame once synchronous scene setup completes
              // so reduceMotion / paused starts still show a crisp interactive frame.
              if (typeof Promise !== "undefined") {
                Promise.resolve().then(function() {
                  if (!disposed && !hasLastT) {
                    scene.renderFrame(0);
                  }
                });
              }

              if (typeof window !== "undefined" && typeof window.requestAnimationFrame === "function") {
                rafId = window.requestAnimationFrame(loop);
              }

              return scene;
            }

            if (typeof window !== "undefined") {
              window.LC3D = {
                createScene: createScene,
                palette: PALETTE
              };
            }
          })();
"""#
}
