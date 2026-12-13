//
//  VisualStage3DEngine.swift
//  LocalBrainKit
//
//  Zero-dependency, 100% offline hardware-accelerated WebGL1 PBR/Blinn-Phong
//  3D engine (`window.LC3D`) with automatic Canvas2D Painter's Algorithm fallback,
//  embedded into VisualStageSandbox's offline HTML bootstrap alongside `window.LCInk`.
//  Supports real GPU depth buffering, opaque + sorted translucent/cutaway passes,
//  metallic/roughness/emissive/rim shading, hierarchical `createGroup` transforms,
//  mechanical & organic primitives (`addBox`, `addGear`, `addCapsule`, `addTube`),
//  projected Retina HTML 3D callout labels, built-in HUD controls (`addToggle`,
//  `addSlider`), damped interactive orbit/pan/zoom/reset, and virtual-time animation.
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
              steel: "#8b9bb4",
              copper: "#e08b5a",
              gold: "#f0c259",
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

            // Column-major 4x4 matrix math (matches WebGL uniformMatrix4fv)
            function mat4Identity() {
              return new Float32Array([
                1, 0, 0, 0,
                0, 1, 0, 0,
                0, 0, 1, 0,
                0, 0, 0, 1
              ]);
            }

            function mat4Mul(a, b) {
              var out = new Float32Array(16);
              for (var c = 0; c < 4; c++) {
                var c4 = c * 4;
                var b0 = b[c4], b1 = b[c4 + 1], b2 = b[c4 + 2], b3 = b[c4 + 3];
                out[c4]     = a[0] * b0 + a[4] * b1 + a[8]  * b2 + a[12] * b3;
                out[c4 + 1] = a[1] * b0 + a[5] * b1 + a[9]  * b2 + a[13] * b3;
                out[c4 + 2] = a[2] * b0 + a[6] * b1 + a[10] * b2 + a[14] * b3;
                out[c4 + 3] = a[3] * b0 + a[7] * b1 + a[11] * b2 + a[15] * b3;
              }
              return out;
            }

            // M = T(pos) * Rz(rz) * Ry(ry) * Rx(rx) * S(scl)
            function mat4FromTRS(pos, rot, scl) {
              var cx = Math.cos(rot[0]), sx = Math.sin(rot[0]);
              var cy = Math.cos(rot[1]), sy = Math.sin(rot[1]);
              var cz = Math.cos(rot[2]), sz = Math.sin(rot[2]);

              var r00 = cz * cy;
              var r01 = cz * sy * sx - sz * cx;
              var r02 = cz * sy * cx + sz * sx;
              var r10 = sz * cy;
              var r11 = sz * sy * sx + cz * cx;
              var r12 = sz * sy * cx - cz * sx;
              var r20 = -sy;
              var r21 = cy * sx;
              var r22 = cy * cx;

              var scx = scl[0], scy = scl[1], scz = scl[2];
              return new Float32Array([
                r00 * scx, r10 * scx, r20 * scx, 0,
                r01 * scy, r11 * scy, r21 * scy, 0,
                r02 * scz, r12 * scz, r22 * scz, 0,
                pos[0],    pos[1],    pos[2],    1
              ]);
            }

            function mat4TransformPoint(m, p) {
              var x = p[0], y = p[1], z = p[2];
              return [
                m[0] * x + m[4] * y + m[8]  * z + m[12],
                m[1] * x + m[5] * y + m[9]  * z + m[13],
                m[2] * x + m[6] * y + m[10] * z + m[14]
              ];
            }

            function mat4NormalMatrix3(m) {
              var a00 = m[0], a01 = m[4], a02 = m[8];
              var a10 = m[1], a11 = m[5], a12 = m[9];
              var a20 = m[2], a21 = m[6], a22 = m[10];

              var c00 = a11 * a22 - a12 * a21;
              var c01 = -(a10 * a22 - a12 * a20);
              var c02 = a10 * a21 - a11 * a20;
              var c10 = -(a01 * a22 - a02 * a21);
              var c11 = a00 * a22 - a02 * a20;
              var c12 = -(a00 * a21 - a01 * a20);
              var c20 = a01 * a12 - a02 * a11;
              var c21 = -(a00 * a12 - a02 * a10);
              var c22 = a00 * a11 - a01 * a10;

              var det = a00 * c00 + a01 * c01 + a02 * c02;
              if (Math.abs(det) < 1e-10) {
                return new Float32Array([a00, a10, a20, a01, a11, a21, a02, a12, a22]);
              }
              var invDet = 1 / det;
              // Inverse-transpose in column-major is cofactor matrix divided by det
              return new Float32Array([
                c00 * invDet, c10 * invDet, c20 * invDet,
                c01 * invDet, c11 * invDet, c21 * invDet,
                c02 * invDet, c12 * invDet, c22 * invDet
              ]);
            }

            function mat4Perspective(fovDeg, aspect, near, far) {
              var f = 1 / Math.tan((fovDeg * Math.PI / 180) * 0.5);
              var nf = 1 / (near - far);
              return new Float32Array([
                f / Math.max(1e-4, aspect), 0, 0, 0,
                0, f, 0, 0,
                0, 0, (far + near) * nf, -1,
                0, 0, (2 * far * near) * nf, 0
              ]);
            }

            function mat4LookAt(eye, target) {
              var f = norm3(sub3(target, eye));
              var s = norm3(cross3(f, [0, 1, 0]));
              var u = cross3(s, f);
              return new Float32Array([
                s[0], u[0], -f[0], 0,
                s[1], u[1], -f[1], 0,
                s[2], u[2], -f[2], 0,
                -dot3(s, eye), -dot3(u, eye), dot3(f, eye), 1
              ]);
            }

            function mat4BasisFromAxis(origin, dir, radius, length) {
              var u = norm3(dir);
              var ref = Math.abs(u[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0];
              var bx = norm3(cross3(u, ref));
              var by = cross3(u, bx);
              return new Float32Array([
                bx[0] * radius, bx[1] * radius, bx[2] * radius, 0,
                u[0]  * length, u[1]  * length, u[2]  * length, 0,
                by[0] * radius, by[1] * radius, by[2] * radius, 0,
                origin[0],      origin[1],      origin[2],      1
              ]);
            }

            function lerp3(a, b, u) {
              return [
                a[0] + (b[0] - a[0]) * u,
                a[1] + (b[1] - a[1]) * u,
                a[2] + (b[2] - a[2]) * u
              ];
            }

            function mat4ScaleAround(wm, s, center) {
              if (Math.abs(s - 1) < 1e-5) return wm;
              var cx = center ? center[0] : 0;
              var cy = center ? center[1] : 0;
              var cz = center ? center[2] : 0;
              var tx = cx * (1 - s);
              var ty = cy * (1 - s);
              var tz = cz * (1 - s);
              var localS = new Float32Array([
                s, 0, 0, 0,
                0, s, 0, 0,
                0, 0, s, 0,
                tx, ty, tz, 1
              ]);
              return mat4Mul(wm, localS);
            }

            function easeOutBackScale(p) {
              if (p <= 0) return 0.08;
              if (p >= 1) return 1.0;
              var c1 = 1.1;
              var c3 = c1 + 1.0;
              var u = p - 1.0;
              var eased = 1.0 + c3 * u * u * u + c1 * u * u;
              return 0.08 + 0.92 * eased;
            }

            function blueprintGLColor(rgb) {
              return [
                clamp(rgb[0] * 0.42 + 0.345 * 0.58 + 0.08, 0, 1),
                clamp(rgb[1] * 0.42 + 0.651 * 0.58 + 0.10, 0, 1),
                clamp(rgb[2] * 0.42 + 1.000 * 0.58 + 0.08, 0, 1)
              ];
            }

            function blueprint2DColor(rgb, alpha) {
              var r = clamp(rgb[0] * 0.42 + 88 * 0.58 + 20, 0, 255);
              var g = clamp(rgb[1] * 0.42 + 166 * 0.58 + 24, 0, 255);
              var b = clamp(rgb[2] * 0.42 + 255 * 0.58 + 20, 0, 255);
              return rgbaStr(r, g, b, alpha);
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

            function colorToGL3(c, fallback) {
              var rgb = parseColor(c, fallback);
              return [rgb[0] / 255, rgb[1] / 255, rgb[2] / 255];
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

            // Build triangulated GPU arrays with crease-angle smooth/flat normals
            function compileMeshBuffers(verts, faces, vertColors, creaseCos) {
              var threshold = creaseCos != null ? creaseCos : 0.669; // cos(48 deg)
              var faceNormals = new Array(faces.length);
              var vertToFaces = new Array(verts.length);
              for (var vi = 0; vi < verts.length; vi++) vertToFaces[vi] = [];

              var triCount = 0;
              var edgeCount = 0;
              for (var fi = 0; fi < faces.length; fi++) {
                var f = faces[fi];
                if (f.length < 3) {
                  faceNormals[fi] = [0, 1, 0];
                  continue;
                }
                var p0 = verts[f[0]], p1 = verts[f[1]], p2 = verts[f[2]];
                var fn = norm3(cross3(sub3(p1, p0), sub3(p2, p0)));
                faceNormals[fi] = fn;
                triCount += f.length - 2;
                edgeCount += f.length;
                for (var k = 0; k < f.length; k++) {
                  vertToFaces[f[k]].push(fi);
                }
              }

              var positions = new Float32Array(triCount * 9);
              var normals = new Float32Array(triCount * 9);
              var colors = vertColors ? new Float32Array(triCount * 9) : null;
              var wirePositions = new Float32Array(edgeCount * 6);

              var pOff = 0;
              var wOff = 0;
              var cx = 0, cy = 0, cz = 0;
              for (var cvi = 0; cvi < verts.length; cvi++) {
                cx += verts[cvi][0]; cy += verts[cvi][1]; cz += verts[cvi][2];
              }
              var center = verts.length > 0 ? [cx / verts.length, cy / verts.length, cz / verts.length] : [0, 0, 0];

              function computeVertNormal(vIdx, fi) {
                var fn = faceNormals[fi];
                if (threshold >= 0.999) return fn;
                var adj = vertToFaces[vIdx];
                var nx = 0, ny = 0, nz = 0;
                for (var ai = 0; ai < adj.length; ai++) {
                  var an = faceNormals[adj[ai]];
                  if (dot3(fn, an) >= threshold) {
                    nx += an[0]; ny += an[1]; nz += an[2];
                  }
                }
                var nl = Math.sqrt(nx * nx + ny * ny + nz * nz);
                return nl > 1e-8 ? [nx / nl, ny / nl, nz / nl] : fn;
              }

              for (var fj = 0; fj < faces.length; fj++) {
                var face = faces[fj];
                if (face.length < 3) continue;
                var n0 = computeVertNormal(face[0], fj);
                var v0 = verts[face[0]];
                var c0 = vertColors ? vertColors[face[0]] : null;
                for (var t = 1; t < face.length - 1; t++) {
                  var idx1 = face[t], idx2 = face[t + 1];
                  var v1 = verts[idx1], v2 = verts[idx2];
                  var n1 = computeVertNormal(idx1, fj);
                  var n2 = computeVertNormal(idx2, fj);

                  positions[pOff]     = v0[0]; positions[pOff + 1] = v0[1]; positions[pOff + 2] = v0[2];
                  positions[pOff + 3] = v1[0]; positions[pOff + 4] = v1[1]; positions[pOff + 5] = v1[2];
                  positions[pOff + 6] = v2[0]; positions[pOff + 7] = v2[1]; positions[pOff + 8] = v2[2];

                  normals[pOff]     = n0[0]; normals[pOff + 1] = n0[1]; normals[pOff + 2] = n0[2];
                  normals[pOff + 3] = n1[0]; normals[pOff + 4] = n1[1]; normals[pOff + 5] = n1[2];
                  normals[pOff + 6] = n2[0]; normals[pOff + 7] = n2[1]; normals[pOff + 8] = n2[2];

                  if (colors) {
                    var c1 = vertColors[idx1], c2 = vertColors[idx2];
                    colors[pOff]     = c0[0]; colors[pOff + 1] = c0[1]; colors[pOff + 2] = c0[2];
                    colors[pOff + 3] = c1[0]; colors[pOff + 4] = c1[1]; colors[pOff + 5] = c1[2];
                    colors[pOff + 6] = c2[0]; colors[pOff + 7] = c2[1]; colors[pOff + 8] = c2[2];
                  }
                  pOff += 9;
                }
                for (var e = 0; e < face.length; e++) {
                  var ea = verts[face[e]];
                  var eb = verts[face[(e + 1) % face.length]];
                  wirePositions[wOff]     = ea[0]; wirePositions[wOff + 1] = ea[1]; wirePositions[wOff + 2] = ea[2];
                  wirePositions[wOff + 3] = eb[0]; wirePositions[wOff + 4] = eb[1]; wirePositions[wOff + 5] = eb[2];
                  wOff += 6;
                }
              }

              return {
                positions: positions,
                normals: normals,
                colors: colors,
                wirePositions: wirePositions,
                vertexCount: triCount * 3,
                wireVertexCount: edgeCount * 2,
                center: center
              };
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
              return { verts: verts, faces: faces, creaseCos: 0.999 };
            }

            function buildSphereMesh(opts) {
              var r = opts.radius != null ? Number(opts.radius) : 1.0;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 20), 6, 48);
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
              return { verts: verts, faces: faces, creaseCos: -1 };
            }

            function buildCylinderMesh(opts) {
              var baseR = opts.radius != null ? Number(opts.radius) : 0.6;
              var rTop = opts.radiusTop != null ? Math.max(0, Number(opts.radiusTop)) : baseR;
              var rBot = opts.radiusBottom != null ? Math.max(0, Number(opts.radiusBottom)) : baseR;
              var h = opts.height != null ? Number(opts.height) : 1.8;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 24), 5, 48);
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
              return { verts: verts, faces: faces, creaseCos: 0.65 };
            }

            function buildConeMesh(opts) {
              var r = opts.radius != null ? Number(opts.radius) : 0.7;
              var h = opts.height != null ? Number(opts.height) : 1.6;
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 24), 5, 48);
              return buildCylinderMesh({ radiusTop: 0, radiusBottom: r, height: h, segments: seg });
            }

            function buildTorusMesh(opts) {
              var R = opts.radius != null ? Number(opts.radius) : 1.2;
              var r = opts.tube != null ? Number(opts.tube) : 0.38;
              var rSeg = clamp(Math.round(opts.radialSegments != null ? Number(opts.radialSegments) : 16), 6, 36);
              var tSeg = clamp(Math.round(opts.tubularSegments != null ? Number(opts.tubularSegments) : 28), 8, 56);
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
              return { verts: verts, faces: faces, creaseCos: -1 };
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
              return { verts: verts, faces: faces, creaseCos: 0.999 };
            }

            function buildGearMesh(opts) {
              var radius = Math.max(0.15, opts.radius != null ? Number(opts.radius) : 1.0);
              var teeth = clamp(Math.round(opts.teeth != null ? Number(opts.teeth) : 12), 6, 48);
              var thickness = Math.max(0.04, opts.thickness != null ? Number(opts.thickness) : 0.32);
              var toothDepth = opts.toothDepth != null ? Number(opts.toothDepth) : radius * 0.22;
              var rOuter = radius + toothDepth * 0.5;
              var rRoot = Math.max(0.08, radius - toothDepth * 0.5);
              var holeR = opts.holeRadius != null ? clamp(Number(opts.holeRadius), 0, rRoot * 0.8) : rRoot * 0.34;
              var hy = thickness * 0.5;

              var profile = [];
              var step = (Math.PI * 2) / teeth;
              for (var i = 0; i < teeth; i++) {
                var a0 = i * step;
                profile.push([rRoot * Math.cos(a0), rRoot * Math.sin(a0)]);
                profile.push([rOuter * Math.cos(a0 + step * 0.14), rOuter * Math.sin(a0 + step * 0.14)]);
                profile.push([rOuter * Math.cos(a0 + step * 0.46), rOuter * Math.sin(a0 + step * 0.46)]);
                profile.push([rRoot * Math.cos(a0 + step * 0.60), rRoot * Math.sin(a0 + step * 0.60)]);
              }

              var n = profile.length;
              var verts = [];
              var faces = [];
              var topOut = 0;
              for (var t0 = 0; t0 < n; t0++) verts.push([profile[t0][0], hy, profile[t0][1]]);
              var botOut = verts.length;
              for (var b0 = 0; b0 < n; b0++) verts.push([profile[b0][0], -hy, profile[b0][1]]);

              for (var s = 0; s < n; s++) {
                var ns = (s + 1) % n;
                faces.push([topOut + s, topOut + ns, botOut + ns, botOut + s]);
              }

              if (holeR > 1e-4) {
                var topIn = verts.length;
                for (var t1 = 0; t1 < n; t1++) {
                  var ang = Math.atan2(profile[t1][1], profile[t1][0]);
                  verts.push([holeR * Math.cos(ang), hy, holeR * Math.sin(ang)]);
                }
                var botIn = verts.length;
                for (var b1 = 0; b1 < n; b1++) {
                  var ang2 = Math.atan2(profile[b1][1], profile[b1][0]);
                  verts.push([holeR * Math.cos(ang2), -hy, holeR * Math.sin(ang2)]);
                }
                for (var k = 0; k < n; k++) {
                  var nk = (k + 1) % n;
                  faces.push([topIn + nk, topIn + k, botIn + k, botIn + nk]);
                  faces.push([topIn + k, topIn + nk, topOut + nk, topOut + k]);
                  faces.push([botIn + nk, botIn + k, botOut + k, botOut + nk]);
                }
              } else {
                var tc = verts.length;
                verts.push([0, hy, 0]);
                var bc = verts.length;
                verts.push([0, -hy, 0]);
                for (var c = 0; c < n; c++) {
                  var nc = (c + 1) % n;
                  faces.push([tc, topOut + nc, topOut + c]);
                  faces.push([bc, botOut + c, botOut + nc]);
                }
              }

              return { verts: verts, faces: faces, creaseCos: 0.92 };
            }

            function buildCapsuleMesh(opts) {
              var r = Math.max(0.03, opts.radius != null ? Number(opts.radius) : 0.28);
              var len = opts.length != null
                ? Math.max(0, Number(opts.length))
                : (opts.height != null ? Math.max(0, Number(opts.height) - 2 * r) : 1.1);
              var seg = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 18), 8, 36);
              var hemiSteps = clamp(Math.round(opts.capSegments != null ? Number(opts.capSegments) : Math.max(4, Math.round(seg * 0.35))), 3, 14);
              var halfLen = len * 0.5;

              var verts = [];
              var faces = [];
              var rings = [];
              verts.push([0, halfLen + r, 0]);

              for (var i = 1; i <= hemiSteps; i++) {
                var phi = (Math.PI * 0.5) * (i / hemiSteps);
                var sp = Math.sin(phi), cp = Math.cos(phi);
                var startIdx = verts.length;
                for (var j = 0; j < seg; j++) {
                  var theta = Math.PI * 2 * (j / seg);
                  verts.push([r * sp * Math.cos(theta), halfLen + r * cp, r * sp * Math.sin(theta)]);
                }
                rings.push(startIdx);
              }
              for (var i2 = 0; i2 < hemiSteps; i2++) {
                var phi2 = Math.PI * 0.5 + (Math.PI * 0.5) * (i2 / hemiSteps);
                var sp2 = Math.sin(phi2), cp2 = Math.cos(phi2);
                var startIdx2 = verts.length;
                for (var j2 = 0; j2 < seg; j2++) {
                  var theta2 = Math.PI * 2 * (j2 / seg);
                  verts.push([r * sp2 * Math.cos(theta2), -halfLen + r * cp2, r * sp2 * Math.sin(theta2)]);
                }
                rings.push(startIdx2);
              }
              var southIdx = verts.length;
              verts.push([0, -halfLen - r, 0]);

              var firstRing = rings[0];
              for (var j0 = 0; j0 < seg; j0++) {
                var nj0 = (j0 + 1) % seg;
                faces.push([0, firstRing + nj0, firstRing + j0]);
              }
              for (var ri = 0; ri < rings.length - 1; ri++) {
                var rowA = rings[ri];
                var rowB = rings[ri + 1];
                for (var j1 = 0; j1 < seg; j1++) {
                  var nj1 = (j1 + 1) % seg;
                  faces.push([rowA + j1, rowA + nj1, rowB + nj1, rowB + j1]);
                }
              }
              var lastRing = rings[rings.length - 1];
              for (var j3 = 0; j3 < seg; j3++) {
                var nj3 = (j3 + 1) % seg;
                faces.push([lastRing + j3, lastRing + nj3, southIdx]);
              }

              return { verts: verts, faces: faces, creaseCos: -1 };
            }

            function buildTubeMesh(opts) {
              var radius = Math.max(0.015, opts.radius != null ? Number(opts.radius) : 0.12);
              var rSeg = clamp(Math.round(opts.radialSegments != null ? Number(opts.radialSegments) : 12), 5, 28);
              var closed = !!opts.closed;
              var pts = [];
              if (typeof opts.fn === "function") {
                var segs = clamp(Math.round(opts.segments != null ? Number(opts.segments) : 40), 4, 160);
                var maxI = closed ? segs - 1 : segs;
                for (var ci = 0; ci <= maxI; ci++) {
                  var u = closed ? (ci / segs) : (ci / segs);
                  try {
                    var p = opts.fn(u);
                    if (p) pts.push(vec3(p));
                  } catch (_) {}
                }
              } else if (Array.isArray(opts.points)) {
                for (var pi = 0; pi < opts.points.length; pi++) {
                  pts.push(vec3(opts.points[pi]));
                }
              }
              if (pts.length < 2) {
                return buildCylinderMesh({ radius: radius, height: 1.4, segments: rSeg });
              }

              var nPts = pts.length;
              var tangents = new Array(nPts);
              for (var ti = 0; ti < nPts; ti++) {
                var prev = closed ? pts[(ti - 1 + nPts) % nPts] : pts[Math.max(0, ti - 1)];
                var next = closed ? pts[(ti + 1) % nPts] : pts[Math.min(nPts - 1, ti + 1)];
                tangents[ti] = norm3(sub3(next, prev));
              }

              // Parallel-transport frame along the tube centerline
              var normals = new Array(nPts);
              var binormals = new Array(nPts);
              var ref = Math.abs(tangents[0][1]) < 0.9 ? [0, 1, 0] : [1, 0, 0];
              normals[0] = norm3(cross3(tangents[0], ref));
              binormals[0] = norm3(cross3(tangents[0], normals[0]));
              for (var k = 1; k < nPts; k++) {
                var prevN = normals[k - 1];
                var tk = tangents[k];
                var proj = sub3(prevN, mul3(tk, dot3(prevN, tk)));
                var pLen = len3(proj);
                normals[k] = pLen > 1e-6 ? mul3(proj, 1 / pLen) : norm3(cross3(tk, Math.abs(tk[1]) < 0.9 ? [0, 1, 0] : [1, 0, 0]));
                binormals[k] = norm3(cross3(tk, normals[k]));
              }

              var verts = [];
              var faces = [];
              for (var ri = 0; ri < nPts; ri++) {
                var c = pts[ri], N = normals[ri], B = binormals[ri];
                for (var j = 0; j < rSeg; j++) {
                  var a = Math.PI * 2 * (j / rSeg);
                  var ca = Math.cos(a) * radius;
                  var sa = Math.sin(a) * radius;
                  verts.push([
                    c[0] + N[0] * ca + B[0] * sa,
                    c[1] + N[1] * ca + B[1] * sa,
                    c[2] + N[2] * ca + B[2] * sa
                  ]);
                }
              }

              var ringCount = closed ? nPts : (nPts - 1);
              for (var r0 = 0; r0 < ringCount; r0++) {
                var r1 = (r0 + 1) % nPts;
                var row0 = r0 * rSeg;
                var row1 = r1 * rSeg;
                for (var j2 = 0; j2 < rSeg; j2++) {
                  var nj2 = (j2 + 1) % rSeg;
                  faces.push([row0 + j2, row0 + nj2, row1 + nj2, row1 + j2]);
                }
              }

              if (!closed && opts.caps !== false) {
                var startCenter = verts.length;
                verts.push(pts[0].slice());
                var endCenter = verts.length;
                verts.push(pts[nPts - 1].slice());
                var lastRow = (nPts - 1) * rSeg;
                for (var cj = 0; cj < rSeg; cj++) {
                  var ncj = (cj + 1) % rSeg;
                  faces.push([startCenter, ncj, cj]);
                  faces.push([endCenter, lastRow + cj, lastRow + ncj]);
                }
              }

              return { verts: verts, faces: faces, creaseCos: 0.65 };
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

            function buildUnitConeBuffer() {
              var seg = 14;
              var verts = [[0, 1, 0], [0, 0, 0]];
              for (var i = 0; i < seg; i++) {
                var a = Math.PI * 2 * (i / seg);
                verts.push([Math.cos(a), 0, Math.sin(a)]);
              }
              var faces = [];
              for (var j = 0; j < seg; j++) {
                var nj = (j + 1) % seg;
                faces.push([0, 2 + nj, 2 + j]);
                faces.push([1, 2 + j, 2 + nj]);
              }
              return compileMeshBuffers(verts, faces, null, 0.65);
            }

            // WebGL1 Shaders (GLSL ES 1.00)
            var MESH_VS = [
              "attribute vec3 aPos;",
              "attribute vec3 aNormal;",
              "attribute vec3 aColor;",
              "uniform mat4 uModel;",
              "uniform mat4 uViewProj;",
              "uniform mat3 uNormalMat;",
              "uniform vec3 uBaseColor;",
              "uniform float uUseVertexColor;",
              "varying vec3 vWorldPos;",
              "varying vec3 vNormal;",
              "varying vec3 vColor;",
              "void main() {",
              "  vec4 wp = uModel * vec4(aPos, 1.0);",
              "  vWorldPos = wp.xyz;",
              "  vNormal = normalize(uNormalMat * aNormal);",
              "  vColor = mix(uBaseColor, aColor, uUseVertexColor);",
              "  gl_Position = uViewProj * wp;",
              "}"
            ].join("\n");

            var MESH_FS = [
              "precision mediump float;",
              "varying vec3 vWorldPos;",
              "varying vec3 vNormal;",
              "varying vec3 vColor;",
              "uniform vec3 uEyePos;",
              "uniform vec3 uKeyDir;",
              "uniform vec3 uFillDir;",
              "uniform vec3 uFogColor;",
              "uniform float uFogStart;",
              "uniform float uFogSpan;",
              "uniform float uFogEnabled;",
              "uniform float uOpacity;",
              "uniform float uMetalness;",
              "uniform float uRoughness;",
              "uniform vec3 uEmissive;",
              "uniform float uEmissiveIntensity;",
              "uniform float uIsGlass;",
              "void main() {",
              "  vec3 N = normalize(vNormal);",
              "  if (!gl_FrontFacing) N = -N;",
              "  vec3 V = normalize(uEyePos - vWorldPos);",
              "  vec3 Lkey = normalize(uKeyDir);",
              "  vec3 Lfill = normalize(uFillDir);",
              "  float diffKey = max(dot(N, Lkey), 0.0);",
              "  float diffFill = max(dot(N, Lfill), 0.0);",
              "  float hemi = N.y * 0.5 + 0.5;",
              "  vec3 ambient = mix(vec3(0.11, 0.14, 0.21), vec3(0.26, 0.30, 0.39), hemi);",
              "  vec3 diffuseAlbedo = vColor * (1.0 - 0.55 * uMetalness);",
              "  vec3 lit = diffuseAlbedo * (ambient + vec3(1.02, 0.99, 0.94) * diffKey * 0.88 + vec3(0.54, 0.76, 1.0) * diffFill * 0.36);",
              "  float rough = clamp(uRoughness, 0.06, 1.0);",
              "  float shininess = mix(112.0, 10.0, rough * rough);",
              "  vec3 Hkey = normalize(Lkey + V);",
              "  vec3 Hfill = normalize(Lfill + V);",
              "  float specKey = pow(max(dot(N, Hkey), 0.0), shininess);",
              "  float specFill = pow(max(dot(N, Hfill), 0.0), max(8.0, shininess * 0.5));",
              "  vec3 specTint = mix(vec3(1.0), vColor * 1.15, uMetalness);",
              "  float specStrength = mix(0.28, 1.15, uMetalness) * (1.12 - 0.65 * rough);",
              "  lit += specTint * (specKey * specStrength + specFill * specStrength * 0.26);",
              "  float ndotv = clamp(dot(N, V), 0.0, 1.0);",
              "  float fresnel = pow(1.0 - ndotv, 2.8);",
              "  vec3 rimColor = mix(vec3(0.35, 0.65, 1.0), vec3(0.76, 0.90, 1.0), uIsGlass);",
              "  lit += rimColor * fresnel * mix(0.28, 0.65, uIsGlass);",
              "  lit += uEmissive * uEmissiveIntensity;",
              "  if (uFogEnabled > 0.5) {",
              "    float dist = length(vWorldPos - uEyePos);",
              "    float fogK = clamp((dist - uFogStart) / max(0.001, uFogSpan), 0.0, 0.42);",
              "    lit = mix(lit, uFogColor, fogK);",
              "  }",
              "  float alpha = uOpacity;",
              "  if (uIsGlass > 0.5) {",
              "    alpha = clamp(uOpacity * 0.44 + fresnel * 0.32, 0.08, 0.88);",
              "  }",
              "  gl_FragColor = vec4(clamp(lit, 0.0, 1.0), alpha);",
              "}"
            ].join("\n");

            var LINE_VS = [
              "attribute vec3 aPos;",
              "uniform mat4 uModel;",
              "uniform mat4 uViewProj;",
              "void main() {",
              "  gl_Position = uViewProj * uModel * vec4(aPos, 1.0);",
              "}"
            ].join("\n");

            var LINE_FS = [
              "precision mediump float;",
              "uniform vec4 uColor;",
              "void main() {",
              "  gl_FragColor = uColor;",
              "}"
            ].join("\n");

            function initWebGL(canvas) {
              var gl = null;
              var ctxOpts = { antialias: true, alpha: true, preserveDrawingBuffer: false };
              try {
                gl = canvas.getContext("webgl", ctxOpts) || canvas.getContext("experimental-webgl", ctxOpts);
              } catch (_) {
                gl = null;
              }
              if (!gl || typeof gl.createShader !== "function" || typeof gl.createProgram !== "function" ||
                  typeof gl.createBuffer !== "function" || typeof gl.drawArrays !== "function") {
                return null;
              }

              function compileShader(type, src) {
                var s = gl.createShader(type);
                if (!s) return null;
                gl.shaderSource(s, src);
                gl.compileShader(s);
                if (typeof gl.getShaderParameter === "function" && !gl.getShaderParameter(s, gl.COMPILE_STATUS)) {
                  try { gl.deleteShader(s); } catch (_) {}
                  return null;
                }
                return s;
              }

              function linkProgram(vsSrc, fsSrc) {
                var vs = compileShader(gl.VERTEX_SHADER, vsSrc);
                var fs = compileShader(gl.FRAGMENT_SHADER, fsSrc);
                if (!vs || !fs) return null;
                var prog = gl.createProgram();
                if (!prog) return null;
                gl.attachShader(prog, vs);
                gl.attachShader(prog, fs);
                gl.linkProgram(prog);
                if (typeof gl.getProgramParameter === "function" && !gl.getProgramParameter(prog, gl.LINK_STATUS)) {
                  try { gl.deleteProgram(prog); } catch (_) {}
                  return null;
                }
                return prog;
              }

              var meshProg = linkProgram(MESH_VS, MESH_FS);
              var lineProg = linkProgram(LINE_VS, LINE_FS);
              if (!meshProg || !lineProg) return null;

              var meshLoc = {
                aPos: gl.getAttribLocation(meshProg, "aPos"),
                aNormal: gl.getAttribLocation(meshProg, "aNormal"),
                aColor: gl.getAttribLocation(meshProg, "aColor"),
                uModel: gl.getUniformLocation(meshProg, "uModel"),
                uViewProj: gl.getUniformLocation(meshProg, "uViewProj"),
                uNormalMat: gl.getUniformLocation(meshProg, "uNormalMat"),
                uBaseColor: gl.getUniformLocation(meshProg, "uBaseColor"),
                uUseVertexColor: gl.getUniformLocation(meshProg, "uUseVertexColor"),
                uEyePos: gl.getUniformLocation(meshProg, "uEyePos"),
                uKeyDir: gl.getUniformLocation(meshProg, "uKeyDir"),
                uFillDir: gl.getUniformLocation(meshProg, "uFillDir"),
                uFogColor: gl.getUniformLocation(meshProg, "uFogColor"),
                uFogStart: gl.getUniformLocation(meshProg, "uFogStart"),
                uFogSpan: gl.getUniformLocation(meshProg, "uFogSpan"),
                uFogEnabled: gl.getUniformLocation(meshProg, "uFogEnabled"),
                uOpacity: gl.getUniformLocation(meshProg, "uOpacity"),
                uMetalness: gl.getUniformLocation(meshProg, "uMetalness"),
                uRoughness: gl.getUniformLocation(meshProg, "uRoughness"),
                uEmissive: gl.getUniformLocation(meshProg, "uEmissive"),
                uEmissiveIntensity: gl.getUniformLocation(meshProg, "uEmissiveIntensity"),
                uIsGlass: gl.getUniformLocation(meshProg, "uIsGlass")
              };

              var lineLoc = {
                aPos: gl.getAttribLocation(lineProg, "aPos"),
                uModel: gl.getUniformLocation(lineProg, "uModel"),
                uViewProj: gl.getUniformLocation(lineProg, "uViewProj"),
                uColor: gl.getUniformLocation(lineProg, "uColor")
              };

              var unitConeData = buildUnitConeBuffer();
              var unitConePosBuf = gl.createBuffer();
              gl.bindBuffer(gl.ARRAY_BUFFER, unitConePosBuf);
              gl.bufferData(gl.ARRAY_BUFFER, unitConeData.positions, gl.STATIC_DRAW);
              var unitConeNormBuf = gl.createBuffer();
              gl.bindBuffer(gl.ARRAY_BUFFER, unitConeNormBuf);
              gl.bufferData(gl.ARRAY_BUFFER, unitConeData.normals, gl.STATIC_DRAW);

              var lineDynBuf = gl.createBuffer();

              return {
                gl: gl,
                meshProg: meshProg,
                lineProg: lineProg,
                meshLoc: meshLoc,
                lineLoc: lineLoc,
                unitCone: {
                  posBuf: unitConePosBuf,
                  normBuf: unitConeNormBuf,
                  vertexCount: unitConeData.vertexCount
                },
                lineDynBuf: lineDynBuf
              };
            }

            function createScene(canvasOrId, opts) {
              var o = opts || {};
              var canvas = typeof canvasOrId === "string"
                ? (typeof document !== "undefined" && document.getElementById ? document.getElementById(canvasOrId) : null)
                : canvasOrId;
              if (!canvas || typeof canvas.getContext !== "function") {
                throw new Error("LC3D.createScene requires a canvas element or valid canvas id");
              }

              var glState = o.renderer === "2d" ? null : initWebGL(canvas);
              var ctx = glState ? null : canvas.getContext("2d");
              if (!glState && !ctx) {
                throw new Error("LC3D.createScene could not acquire a WebGL or Canvas2D context");
              }

              var initialYaw = o.yaw != null ? Number(o.yaw) : 0.65;
              var initialPitch = clamp(o.pitch != null ? Number(o.pitch) : 0.42, -1.48, 1.48);
              var initialDistance = clamp(o.distance != null ? Number(o.distance) : 7.5, 1.8, 28);
              var initialTarget = vec3(o.target, [0, 0, 0]);
              var initialAutoRotate = o.autoRotate === false ? 0 : (o.autoRotate != null ? Number(o.autoRotate) : 0.35);

              var camera = {
                yaw: initialYaw,
                pitch: initialPitch,
                distance: initialDistance,
                fov: clamp(o.fov != null ? Number(o.fov) : 46, 15, 110),
                target: initialTarget.slice()
              };
              var velYaw = 0;
              var velPitch = 0;

              var sceneStyle = o.style || "shaded";
              var background = o.background != null ? o.background : "transparent";
              var dragOrbitEnabled = o.dragOrbit !== false;
              var zoomEnabled = o.zoom !== false;
              var fogEnabled = o.fog !== false;
              var autoRotateSpeed = initialAutoRotate;
              var autoRotatePausedByUser = false;

              var lightKey = norm3(vec3(o.lightDir, [0.55, 0.82, 0.60]));
              var lightFill = norm3([-0.72, 0.34, -0.58]);
              var lightRim = norm3([-0.62, 0.36, -0.70]);

              var rootNodes = [];
              var updateCallbacks = [];
              var nextNodeId = 1;
              var nextBuildIndex = 0;
              var disposed = false;
              var rafId = 0;
              var lastT = 0;
              var hasLastT = false;
              var width = 640;
              var height = 360;
              var dpr = 1;
              var dragging = false;
              var dragPanning = false;
              var lastPointerX = 0;
              var lastPointerY = 0;

              function isReduceMotionActive() {
                return typeof window !== "undefined" && window.__lcReduceMotion === true;
              }

              var initialProgressiveOption = o.progressiveBuild;
              var globalProgressiveDisabled = (typeof window !== "undefined" && window.__lc3DProgressiveBuild === false);
              var progressiveBuildEnabled = !isReduceMotionActive() &&
                initialProgressiveOption !== false &&
                (!globalProgressiveDisabled || initialProgressiveOption === true);
              var explicitBuildDuration = (o.buildDuration != null && isFinite(Number(o.buildDuration)) && Number(o.buildDuration) > 0)
                ? Number(o.buildDuration)
                : null;

              function buildCategoryForType(type) {
                if (type === "grid" || type === "axes") return 0;
                if (type === "mesh" || type === "surface") return 1;
                if (type === "curve3d" || type === "vector") return 2;
                if (type === "label3d") return 3;
                return -1;
              }

              // DOM overlays for Retina 3D callout labels and interactive HUD
              var hasDOMOverlay = !!(
                typeof document !== "undefined" &&
                typeof document.createElement === "function" &&
                canvas.parentNode &&
                typeof canvas.parentNode.appendChild === "function"
              );
              var labelLayer = null;
              var labelElements = Object.create(null);
              var hudLayer = null;
              var buildPill = null;
              var buildPillText = null;

              if (hasDOMOverlay) {
                try {
                  if (canvas.parentNode.style && !canvas.parentNode.style.position) {
                    canvas.parentNode.style.position = "relative";
                  }
                  labelLayer = document.createElement("div");
                  labelLayer.className = "lc3d-labels";
                  if (labelLayer.style) {
                    labelLayer.style.position = "absolute";
                    labelLayer.style.left = "0";
                    labelLayer.style.top = "0";
                    labelLayer.style.right = "0";
                    labelLayer.style.bottom = "0";
                    labelLayer.style.pointerEvents = "none";
                    labelLayer.style.overflow = "hidden";
                    labelLayer.style.zIndex = "2";
                  }
                  canvas.parentNode.appendChild(labelLayer);
                } catch (_) {
                  labelLayer = null;
                  hasDOMOverlay = false;
                }
              }

              function ensureHudLayer() {
                if (hudLayer || !hasDOMOverlay) return hudLayer;
                try {
                  hudLayer = document.createElement("div");
                  hudLayer.className = "lc3d-hud";
                  if (hudLayer.style) {
                    hudLayer.style.position = "absolute";
                    hudLayer.style.left = "12px";
                    hudLayer.style.bottom = "12px";
                    hudLayer.style.zIndex = "4";
                    hudLayer.style.display = "flex";
                    hudLayer.style.flexWrap = "wrap";
                    hudLayer.style.gap = "6px";
                    hudLayer.style.alignItems = "center";
                    hudLayer.style.pointerEvents = "auto";
                    hudLayer.style.maxWidth = "calc(100% - 24px)";
                  }
                  var stopEv = function(e) {
                    if (e && typeof e.stopPropagation === "function") e.stopPropagation();
                  };
                  if (typeof hudLayer.addEventListener === "function") {
                    hudLayer.addEventListener("pointerdown", stopEv);
                    hudLayer.addEventListener("mousedown", stopEv);
                    hudLayer.addEventListener("wheel", stopEv);
                    hudLayer.addEventListener("dblclick", stopEv);
                  }
                  canvas.parentNode.appendChild(hudLayer);
                } catch (_) {
                  hudLayer = null;
                }
                return hudLayer;
              }

              var scene = {
                canvas: canvas,
                camera: camera,
                renderer: glState ? "webgl" : "2d",
                lastFrameStats: {
                  renderer: glState ? "webgl" : "2d",
                  polygons: 0,
                  triangles: 0,
                  strokes: 0,
                  labels: 0,
                  opaqueDraws: 0,
                  translucentDraws: 0,
                  width: width,
                  height: height
                }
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

              function releaseNodeGPU(node) {
                if (glState && node._gl) {
                  var gl = glState.gl;
                  try {
                    if (node._gl.posBuf) gl.deleteBuffer(node._gl.posBuf);
                    if (node._gl.normBuf) gl.deleteBuffer(node._gl.normBuf);
                    if (node._gl.colBuf) gl.deleteBuffer(node._gl.colBuf);
                    if (node._gl.wireBuf) gl.deleteBuffer(node._gl.wireBuf);
                  } catch (_) {}
                  node._gl = null;
                }
                if (node.children) {
                  for (var i = 0; i < node.children.length; i++) {
                    releaseNodeGPU(node.children[i]);
                  }
                }
              }

              function detachNode(node) {
                if (!node) return;
                if (node.parent && Array.isArray(node.parent.children)) {
                  var pIdx = node.parent.children.indexOf(node);
                  if (pIdx >= 0) node.parent.children.splice(pIdx, 1);
                  node.parent = null;
                } else {
                  var rIdx = rootNodes.indexOf(node);
                  if (rIdx >= 0) rootNodes.splice(rIdx, 1);
                }
              }

              function removeNode(node) {
                detachNode(node);
                releaseNodeGPU(node);
              }

              function isAncestor(potentialAncestor, target) {
                var cur = target;
                while (cur) {
                  if (cur === potentialAncestor) return true;
                  cur = cur.parent;
                }
                return false;
              }

              function attachHandleMethods(node) {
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
                node.setColor = function(hex) {
                  node.color = hex != null ? hex : node.color;
                  return node;
                };
                node.setOpacity = function(a) {
                  node.opacity = clamp(Number(a), 0, 1);
                  return node;
                };
                node.setEmissive = function(hex, intensity) {
                  node.emissive = hex || null;
                  if (intensity != null && isFinite(Number(intensity))) {
                    node.emissiveIntensity = clamp(Number(intensity), 0, 4);
                  } else if (hex) {
                    if (!node.emissiveIntensity) node.emissiveIntensity = 1.0;
                  } else {
                    node.emissiveIntensity = 0;
                  }
                  return node;
                };
                node.setVisible = function(flag) {
                  node.visible = !!flag;
                  return node;
                };
                node.remove = function(child) {
                  if (child && node.children) {
                    var idx = node.children.indexOf(child);
                    if (idx >= 0) {
                      node.children.splice(idx, 1);
                      child.parent = null;
                      releaseNodeGPU(child);
                    }
                    return node;
                  }
                  removeNode(node);
                };
                return node;
              }

              function registerNode(node, cfg) {
                if (cfg && cfg.parent && typeof cfg.parent.add === "function") {
                  cfg.parent.add(node);
                } else {
                  rootNodes.push(node);
                }
                return node;
              }

              function makeBaseNode(type, optsIn, defaults) {
                var cfg = optsIn || {};
                var def = defaults || {};
                var hasEmissive = cfg.emissive != null && cfg.emissive !== "";
                var node = {
                  id: nextNodeId++,
                  type: type,
                  parent: null,
                  pos: vec3(cfg.pos, def.pos || [0, 0, 0]),
                  rot: vec3(cfg.rot, def.rot || [0, 0, 0]),
                  scale: scale3(cfg.scale != null ? cfg.scale : (def.scale || [1, 1, 1])),
                  color: cfg.color != null ? cfg.color : (def.color || PALETTE.blue),
                  opacity: cfg.opacity != null ? clamp(Number(cfg.opacity), 0, 1) : (def.opacity != null ? def.opacity : 1),
                  metalness: cfg.metalness != null ? clamp(Number(cfg.metalness), 0, 1) : (def.metalness != null ? def.metalness : 0.35),
                  roughness: cfg.roughness != null ? clamp(Number(cfg.roughness), 0.06, 1) : (def.roughness != null ? def.roughness : 0.45),
                  emissive: hasEmissive ? cfg.emissive : null,
                  emissiveIntensity: cfg.emissiveIntensity != null ? clamp(Number(cfg.emissiveIntensity), 0, 4) : (hasEmissive ? 1.0 : 0),
                  visible: cfg.visible !== false,
                  wireframe: !!cfg.wireframe,
                  doubleSided: cfg.doubleSided != null ? !!cfg.doubleSided : !!def.doubleSided,
                  style: cfg.style || null,
                  _buildIndex: type === "group" ? -1 : nextBuildIndex++,
                  _buildCategory: buildCategoryForType(type),
                  _addedAtT: hasLastT ? Math.max(0.001, lastT) : 0,
                  _gl: null
                };
                return attachHandleMethods(node);
              }

              scene.createGroup = function(cfg) {
                var c = cfg || {};
                var grp = makeBaseNode("group", c, {});
                grp.children = [];
                grp.add = function(child) {
                  if (!child || child === grp || isAncestor(child, grp)) return grp;
                  detachNode(child);
                  child.parent = grp;
                  grp.children.push(child);
                  return grp;
                };
                return registerNode(grp, c);
              };

              scene.addCube = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.blue });
                node.mesh = buildCubeMesh(c);
                return registerNode(node, c);
              };

              scene.addBox = function(cfg) {
                return scene.addCube(cfg);
              };

              scene.addSphere = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.blue });
                node.mesh = buildSphereMesh(c);
                return registerNode(node, c);
              };

              scene.addCylinder = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.green });
                node.mesh = buildCylinderMesh(c);
                return registerNode(node, c);
              };

              scene.addCone = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.amber });
                node.mesh = buildConeMesh(c);
                return registerNode(node, c);
              };

              scene.addTorus = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.violet });
                node.mesh = buildTorusMesh(c);
                return registerNode(node, c);
              };

              scene.addPlane = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.blue, opacity: 0.35, doubleSided: true });
                node.mesh = buildPlaneMesh(c);
                return registerNode(node, c);
              };

              scene.addGear = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.amber, metalness: 0.78, roughness: 0.28 });
                node.mesh = buildGearMesh(c);
                return registerNode(node, c);
              };

              scene.addCapsule = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.slate, metalness: 0.65, roughness: 0.32 });
                node.mesh = buildCapsuleMesh(c);
                return registerNode(node, c);
              };

              scene.addTube = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("mesh", c, { color: PALETTE.coral, metalness: 0.5, roughness: 0.38 });
                node.mesh = buildTubeMesh(c);
                return registerNode(node, c);
              };

              scene.addGrid = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("grid", c, { color: "rgba(159,176,199,0.22)", opacity: 1 });
                node.size = c.size != null ? Number(c.size) : 6;
                node.divisions = clamp(Math.round(c.divisions != null ? Number(c.divisions) : 12), 2, 40);
                node.y = c.y != null ? Number(c.y) : 0;
                node.accentColor = c.accentColor || "rgba(159,176,199,0.42)";
                return registerNode(node, c);
              };

              scene.addAxes = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("axes", c, { color: PALETTE.white, opacity: 1 });
                node.length = c.length != null ? Number(c.length) : 3.0;
                node.labels = c.labels === false ? null : (Array.isArray(c.labels) ? c.labels : ["X", "Y", "Z"]);
                node.showNegative = !!c.showNegative;
                return registerNode(node, c);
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
                return registerNode(node, c);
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
                return registerNode(node, c);
              };

              scene.addSurface = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("surface", c, {
                  color: PALETTE.blue,
                  opacity: 0.94,
                  metalness: 0.22,
                  roughness: 0.42,
                  doubleSided: true
                });
                node.fn = typeof c.fn === "function" ? c.fn : function(x, z) { return 0; };
                node.xRange = Array.isArray(c.xRange) && c.xRange.length >= 2 ? [Number(c.xRange[0]), Number(c.xRange[1])] : [-2.5, 2.5];
                node.zRange = Array.isArray(c.zRange) && c.zRange.length >= 2 ? [Number(c.zRange[0]), Number(c.zRange[1])] : [-2.5, 2.5];
                var baseSteps = clamp(Math.round(c.steps != null ? Number(c.steps) : 20), 4, 44);
                node.xSteps = clamp(Math.round(c.xSteps != null ? Number(c.xSteps) : baseSteps), 4, 44);
                node.zSteps = clamp(Math.round(c.zSteps != null ? Number(c.zSteps) : baseSteps), 4, 44);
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
                return registerNode(node, c);
              };

              scene.addLabel3D = function(cfg) {
                var c = cfg || {};
                var node = makeBaseNode("label3d", c, { color: PALETTE.white, opacity: 1 });
                node.text = c.text != null ? String(c.text) : "";
                node.background = c.background || "rgba(13,19,30,0.86)";
                node.borderColor = c.borderColor || null;
                node.fontSize = c.fontSize != null ? Number(c.fontSize) : 11.5;
                node.offset = Array.isArray(c.offset) && c.offset.length >= 2 ? [Number(c.offset[0]) || 0, Number(c.offset[1]) || 0] : [0, -10];
                node.setText = function(txt) {
                  node.text = txt != null ? String(txt) : "";
                  return node;
                };
                return registerNode(node, c);
              };

              // Built-in 1-line HUD controls
              scene.addToggle = function(label, initialValue, onChange) {
                var val = !!initialValue;
                var btn = null;
                var dot = null;
                var hud = ensureHudLayer();

                function syncVisual() {
                  if (!btn) return;
                  if (btn.classList && typeof btn.classList.toggle === "function") {
                    btn.classList.toggle("lc3d-on", val);
                  }
                  if (btn.style) {
                    btn.style.borderColor = val ? "rgba(88,166,255,0.68)" : "rgba(159,176,199,0.28)";
                    btn.style.color = val ? "#e8edf5" : "#9fb0c7";
                    btn.style.background = val ? "rgba(24,42,68,0.88)" : "rgba(13,19,30,0.82)";
                  }
                  if (dot && dot.style) {
                    dot.style.background = val ? "#58a6ff" : "#516178";
                  }
                }

                if (hud) {
                  try {
                    btn = document.createElement("button");
                    btn.type = "button";
                    btn.className = "lc3d-btn";
                    if (btn.style) {
                      btn.style.display = "inline-flex";
                      btn.style.alignItems = "center";
                      btn.style.gap = "6px";
                      btn.style.padding = "5px 10px";
                      btn.style.borderRadius = "999px";
                      btn.style.border = "1px solid rgba(159,176,199,0.28)";
                      btn.style.fontSize = "11.5px";
                      btn.style.fontWeight = "600";
                      btn.style.cursor = "pointer";
                      btn.style.fontFamily = "-apple-system, BlinkMacSystemFont, system-ui, sans-serif";
                      btn.style.backdropFilter = "blur(8px)";
                    }
                    dot = document.createElement("span");
                    if (dot.style) {
                      dot.style.width = "6px";
                      dot.style.height = "6px";
                      dot.style.borderRadius = "50%";
                      dot.style.display = "inline-block";
                    }
                    var txt = document.createElement("span");
                    txt.textContent = String(label || "Toggle");
                    btn.appendChild(dot);
                    btn.appendChild(txt);
                    syncVisual();
                    if (typeof btn.addEventListener === "function") {
                      btn.addEventListener("click", function(e) {
                        if (e && typeof e.stopPropagation === "function") e.stopPropagation();
                        val = !val;
                        syncVisual();
                        if (typeof onChange === "function") {
                          try { onChange(val); } catch (err) { if (typeof console !== "undefined" && console.error) console.error(err); }
                        }
                        scene.renderFrame(lastT);
                      });
                    }
                    hud.appendChild(btn);
                  } catch (_) {
                    btn = null;
                  }
                }

                return {
                  element: btn,
                  getValue: function() { return val; },
                  setValue: function(next) {
                    val = !!next;
                    syncVisual();
                    if (typeof onChange === "function") {
                      try { onChange(val); } catch (_) {}
                    }
                    scene.renderFrame(lastT);
                  },
                  remove: function() {
                    if (btn && btn.parentNode) btn.parentNode.removeChild(btn);
                  }
                };
              };

              scene.addSlider = function(label, min, max, initialValue, onChange, step) {
                var lo = isFinite(Number(min)) ? Number(min) : 0;
                var hi = isFinite(Number(max)) ? Number(max) : 1;
                if (hi <= lo) hi = lo + 1;
                var st = (step != null && isFinite(Number(step)) && Number(step) > 0)
                  ? Number(step)
                  : ((hi - lo) <= 2 ? 0.05 : ((hi - lo) <= 20 ? 0.1 : 1));
                var val = clamp(initialValue != null ? Number(initialValue) : lo, lo, hi);
                var wrap = null;
                var input = null;
                var readout = null;
                var hud = ensureHudLayer();

                function fmtVal(v) {
                  return st < 1 ? (Math.round(v * 100) / 100).toFixed(st < 0.1 ? 2 : 1) : String(Math.round(v));
                }

                if (hud) {
                  try {
                    wrap = document.createElement("label");
                    wrap.className = "lc3d-slider";
                    if (wrap.style) {
                      wrap.style.display = "inline-flex";
                      wrap.style.alignItems = "center";
                      wrap.style.gap = "7px";
                      wrap.style.padding = "4px 10px";
                      wrap.style.borderRadius = "999px";
                      wrap.style.border = "1px solid rgba(159,176,199,0.28)";
                      wrap.style.background = "rgba(13,19,30,0.84)";
                      wrap.style.color = "#e8edf5";
                      wrap.style.fontSize = "11.5px";
                      wrap.style.fontWeight = "600";
                      wrap.style.fontFamily = "-apple-system, BlinkMacSystemFont, system-ui, sans-serif";
                      wrap.style.backdropFilter = "blur(8px)";
                    }
                    var nameEl = document.createElement("span");
                    nameEl.textContent = String(label || "Value");
                    if (nameEl.style) nameEl.style.color = "#9fb0c7";

                    input = document.createElement("input");
                    input.type = "range";
                    input.min = String(lo);
                    input.max = String(hi);
                    input.step = String(st);
                    input.value = String(val);
                    if (input.style) {
                      input.style.width = "76px";
                      input.style.accentColor = "#58a6ff";
                      input.style.cursor = "pointer";
                    }

                    readout = document.createElement("span");
                    readout.textContent = fmtVal(val);
                    if (readout.style) {
                      readout.style.minWidth = "28px";
                      readout.style.textAlign = "right";
                      readout.style.fontVariantNumeric = "tabular-nums";
                    }

                    if (typeof input.addEventListener === "function") {
                      input.addEventListener("input", function(e) {
                        if (e && typeof e.stopPropagation === "function") e.stopPropagation();
                        val = clamp(Number(input.value), lo, hi);
                        readout.textContent = fmtVal(val);
                        if (typeof onChange === "function") {
                          try { onChange(val); } catch (err) { if (typeof console !== "undefined" && console.error) console.error(err); }
                        }
                        scene.renderFrame(lastT);
                      });
                    }

                    wrap.appendChild(nameEl);
                    wrap.appendChild(input);
                    wrap.appendChild(readout);
                    hud.appendChild(wrap);
                  } catch (_) {
                    wrap = null;
                  }
                }

                return {
                  element: wrap,
                  getValue: function() { return val; },
                  setValue: function(next) {
                    val = clamp(Number(next), lo, hi);
                    if (input) input.value = String(val);
                    if (readout) readout.textContent = fmtVal(val);
                    if (typeof onChange === "function") {
                      try { onChange(val); } catch (_) {}
                    }
                    scene.renderFrame(lastT);
                  },
                  remove: function() {
                    if (wrap && wrap.parentNode) wrap.parentNode.removeChild(wrap);
                  }
                };
              };

              scene.setTarget = function(x, y, z) {
                camera.target = Array.isArray(x) ? vec3(x, camera.target) : [Number(x) || 0, Number(y) || 0, Number(z) || 0];
                return scene;
              };

              scene.setCamera = function(cfg) {
                var c = cfg || {};
                if (c.yaw != null) camera.yaw = Number(c.yaw);
                if (c.pitch != null) camera.pitch = clamp(Number(c.pitch), -1.48, 1.48);
                if (c.distance != null) camera.distance = clamp(Number(c.distance), 1.8, 28);
                if (c.fov != null) camera.fov = clamp(Number(c.fov), 15, 110);
                if (c.target != null) camera.target = vec3(c.target, camera.target);
                velYaw = 0;
                velPitch = 0;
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
                velYaw = 0;
                velPitch = 0;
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
                for (var i = 0; i < rootNodes.length; i++) {
                  releaseNodeGPU(rootNodes[i]);
                }
                rootNodes.length = 0;
                return scene;
              };

              var FULL_BUILD_STATE = {
                visible: true,
                p: 1,
                scaleFactor: 1,
                solidAlphaFactor: 1,
                wireAlpha: 0,
                segmentProgress: 1,
                labelSlideY: 0,
                labelAlphaFactor: 1
              };

              function computeBuildLayout(entries) {
                var byCat = [[], [], [], []];
                var dynamicCount = 0;
                for (var i = 0; i < entries.length; i++) {
                  var n = entries[i].node;
                  if (!n || n._buildCategory < 0) continue;
                  if (n._addedAtT > 0) {
                    dynamicCount++;
                  } else if (n._buildCategory >= 0 && n._buildCategory <= 3) {
                    byCat[n._buildCategory].push(n);
                  }
                }
                var ranks = Object.create(null);
                var counts = [0, 0, 0, 0];
                for (var c = 0; c < 4; c++) {
                  var arr = byCat[c];
                  arr.sort(function(a, b) { return a._buildIndex - b._buildIndex; });
                  counts[c] = arr.length;
                  for (var r = 0; r < arr.length; r++) {
                    ranks[arr[r].id] = r;
                  }
                }
                var startupNonStructural = counts[1] + counts[2] + counts[3];
                var duration = explicitBuildDuration != null
                  ? explicitBuildDuration
                  : clamp(1.6 + startupNonStructural * 0.085, 2.0, 4.2);
                return {
                  counts: counts,
                  ranks: ranks,
                  startupNonStructural: startupNonStructural,
                  dynamicCount: dynamicCount,
                  duration: duration
                };
              }

              function computeBuildState(node, t, layout) {
                if (!progressiveBuildEnabled || !node || node._buildCategory < 0) {
                  return FULL_BUILD_STATE;
                }
                var cat = node._buildCategory;
                var startT = 0;
                var dur = 0.48;
                if (node._addedAtT > 0) {
                  startT = node._addedAtT;
                  dur = 0.50;
                } else {
                  var rank = layout.ranks[node.id] || 0;
                  var count = layout.counts[cat] || 1;
                  var frac = count > 1 ? (rank / (count - 1)) : 0;
                  if (cat === 0) {
                    startT = 0.0;
                    dur = 0.45;
                  } else if (cat === 1) {
                    dur = 0.48;
                    var maxMeshStart = Math.max(0.25, layout.duration * 0.78 - dur * 0.5);
                    startT = 0.25 + frac * (maxMeshStart - 0.25);
                  } else if (cat === 2) {
                    dur = 0.45;
                    var maxCurveStart = Math.max(0.35, layout.duration * 0.85 - dur * 0.5);
                    startT = 0.35 + frac * (maxCurveStart - 0.35);
                  } else {
                    dur = 0.32;
                    var minLblStart = layout.duration * 0.55;
                    var maxLblStart = Math.max(minLblStart, layout.duration - dur);
                    startT = minLblStart + frac * (maxLblStart - minLblStart);
                  }
                }

                var p = clamp((t - startT) / Math.max(0.05, dur), 0, 1);
                if (p <= 0.001) {
                  return {
                    visible: false,
                    p: 0,
                    scaleFactor: 0.001,
                    solidAlphaFactor: 0,
                    wireAlpha: 0,
                    segmentProgress: 0,
                    labelSlideY: 10,
                    labelAlphaFactor: 0
                  };
                }
                if (p >= 0.999) {
                  return FULL_BUILD_STATE;
                }

                var easeOut = 1 - Math.pow(1 - p, 3);
                if (cat === 0) {
                  return {
                    visible: true,
                    p: p,
                    scaleFactor: 0.05 + 0.95 * easeOut,
                    solidAlphaFactor: easeOut,
                    wireAlpha: 0,
                    segmentProgress: easeOut,
                    labelSlideY: 0,
                    labelAlphaFactor: easeOut
                  };
                }
                if (cat === 1) {
                  var scaleFactor = easeOutBackScale(p);
                  var solidAlphaFactor;
                  var wireAlpha;
                  if (p <= 0.42) {
                    var u1 = clamp(p / 0.42, 0, 1);
                    solidAlphaFactor = 0.15 * u1 * u1;
                    wireAlpha = 0.78 * (1 - Math.pow(1 - u1, 2));
                  } else {
                    var u2 = clamp((p - 0.42) / 0.58, 0, 1);
                    var e2 = 1 - Math.pow(1 - u2, 3);
                    solidAlphaFactor = 0.15 + 0.85 * e2;
                    wireAlpha = node.wireframe ? 0 : (0.75 * (1 - e2));
                  }
                  return {
                    visible: true,
                    p: p,
                    scaleFactor: scaleFactor,
                    solidAlphaFactor: solidAlphaFactor,
                    wireAlpha: wireAlpha,
                    segmentProgress: 1,
                    labelSlideY: 0,
                    labelAlphaFactor: 1
                  };
                }
                if (cat === 2) {
                  return {
                    visible: true,
                    p: p,
                    scaleFactor: 1,
                    solidAlphaFactor: clamp(p * 2.5, 0, 1),
                    wireAlpha: 0,
                    segmentProgress: easeOut,
                    labelSlideY: 0,
                    labelAlphaFactor: clamp((p - 0.45) / 0.55, 0, 1)
                  };
                }
                return {
                  visible: true,
                  p: p,
                  scaleFactor: 1,
                  solidAlphaFactor: 1,
                  wireAlpha: 0,
                  segmentProgress: 1,
                  labelSlideY: (1 - easeOut) * 10,
                  labelAlphaFactor: easeOut
                };
              }

              function computeBuildProgress(t, entries, layout) {
                if (!progressiveBuildEnabled) return 1;
                if (layout.dynamicCount > 0) {
                  var sum = 0;
                  var total = 0;
                  for (var i = 0; i < entries.length; i++) {
                    var n = entries[i].node;
                    if (!n || n._buildCategory <= 0) continue;
                    sum += computeBuildState(n, t, layout).p;
                    total++;
                  }
                  return total > 0 ? clamp(sum / total, 0, 1) : 1;
                }
                if (layout.startupNonStructural === 0) {
                  return clamp(t / 0.45, 0, 1);
                }
                return clamp(t / Math.max(0.1, layout.duration), 0, 1);
              }

              function syncBuildPill(progress) {
                if (!hasDOMOverlay) return;
                var liveStreamActive = (typeof window !== "undefined" && window.__lcLiveStreamActive === true);
                if (!progressiveBuildEnabled || liveStreamActive || progress >= 0.99) {
                  if (buildPill && buildPill.style) {
                    buildPill.style.opacity = "0";
                    buildPill.style.pointerEvents = "none";
                    if (progress >= 0.999 || !progressiveBuildEnabled || liveStreamActive) {
                      buildPill.style.display = "none";
                    }
                  }
                  return;
                }
                if (!buildPill) {
                  try {
                    buildPill = document.createElement("div");
                    buildPill.className = "lc3d-build-pill";
                    if (buildPill.style) {
                      buildPill.style.position = "absolute";
                      buildPill.style.left = "12px";
                      buildPill.style.bottom = hudLayer ? "48px" : "12px";
                      buildPill.style.zIndex = "5";
                      buildPill.style.display = "inline-flex";
                      buildPill.style.alignItems = "center";
                      buildPill.style.gap = "6px";
                      buildPill.style.padding = "4px 10px";
                      buildPill.style.borderRadius = "999px";
                      buildPill.style.border = "1px solid rgba(88,166,255,0.42)";
                      buildPill.style.background = "rgba(13,19,30,0.86)";
                      buildPill.style.color = "#cfe3ff";
                      buildPill.style.fontSize = "11px";
                      buildPill.style.fontWeight = "600";
                      buildPill.style.fontFamily = "-apple-system, BlinkMacSystemFont, system-ui, sans-serif";
                      buildPill.style.fontVariantNumeric = "tabular-nums";
                      buildPill.style.pointerEvents = "none";
                      buildPill.style.backdropFilter = "blur(8px)";
                      buildPill.style.transition = "opacity 240ms ease";
                    }
                    var pDot = document.createElement("span");
                    if (pDot.style) {
                      pDot.style.width = "6px";
                      pDot.style.height = "6px";
                      pDot.style.borderRadius = "50%";
                      pDot.style.background = "#58a6ff";
                      pDot.style.display = "inline-block";
                    }
                    buildPillText = document.createElement("span");
                    buildPill.appendChild(pDot);
                    buildPill.appendChild(buildPillText);
                    canvas.parentNode.appendChild(buildPill);
                  } catch (_) {
                    buildPill = null;
                    return;
                  }
                }
                if (buildPill && buildPill.style) {
                  buildPill.style.bottom = hudLayer ? "48px" : "12px";
                  buildPill.style.display = "inline-flex";
                  buildPill.style.opacity = "1";
                }
                if (buildPillText) {
                  var pct = Math.round(clamp(progress, 0, 1) * 100);
                  buildPillText.textContent = "Assembling 3D \u00B7 " + pct + "%";
                }
              }

              scene.setProgressiveBuild = function(enabled, durationSeconds) {
                progressiveBuildEnabled = !!enabled && !isReduceMotionActive();
                if (durationSeconds != null && isFinite(Number(durationSeconds)) && Number(durationSeconds) > 0) {
                  explicitBuildDuration = Number(durationSeconds);
                }
                scene.renderFrame(lastT);
                return scene;
              };

              scene.getBuildProgress = function(tSeconds) {
                var t = (tSeconds != null && isFinite(Number(tSeconds))) ? Number(tSeconds) : lastT;
                if (!progressiveBuildEnabled) return 1;
                var entries = [];
                collectVisibleNodes(rootNodes, null, entries);
                var layout = computeBuildLayout(entries);
                return computeBuildProgress(t, entries, layout);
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
                var vertColors = [];
                for (var vi = 0; vi < ys.length; vi++) {
                  var rgb = heightGradientRGB((ys[vi] - minY) / span);
                  vertColors.push([rgb[0] / 255, rgb[1] / 255, rgb[2] / 255]);
                }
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
                node._cachedGrid = { verts: verts, faces: faces, faceHeights: faceHeights, vertColors: vertColors };
                node._cachedTime = t;
                node._gpuDirty = true;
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
                var view = mat4LookAt(eye, camera.target);
                var proj = mat4Perspective(camera.fov, width / Math.max(1, height), 0.1, 160);
                var viewProj = mat4Mul(proj, view);
                return {
                  eye: eye,
                  forward: forward,
                  right: right,
                  up: up,
                  focal: focal,
                  cx: width * 0.5,
                  cy: height * 0.5,
                  view: view,
                  proj: proj,
                  viewProj: viewProj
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

              function collectVisibleNodes(list, parentMat, out) {
                for (var i = 0; i < list.length; i++) {
                  var n = list[i];
                  if (!n || !n.visible) continue;
                  var localMat = mat4FromTRS(n.pos, n.rot, n.scale);
                  var worldMat = parentMat ? mat4Mul(parentMat, localMat) : localMat;
                  if (n.type === "group") {
                    if (n.children && n.children.length > 0) {
                      collectVisibleNodes(n.children, worldMat, out);
                    }
                  } else {
                    out.push({ node: n, worldMat: worldMat });
                  }
                }
              }

              function syncDOMLabels(labelItems) {
                if (!labelLayer) return;
                var activeKeys = Object.create(null);
                for (var i = 0; i < labelItems.length; i++) {
                  var item = labelItems[i];
                  var key = item.key;
                  activeKeys[key] = true;
                  var el = labelElements[key];
                  if (!el) {
                    el = document.createElement("div");
                    el.className = "lc3d-label";
                    if (el.style) {
                      el.style.position = "absolute";
                      el.style.left = "0";
                      el.style.top = "0";
                      el.style.display = "inline-flex";
                      el.style.alignItems = "center";
                      el.style.gap = "5px";
                      el.style.padding = "3px 8px";
                      el.style.borderRadius = "999px";
                      el.style.whiteSpace = "nowrap";
                      el.style.fontFamily = "-apple-system, BlinkMacSystemFont, system-ui, sans-serif";
                      el.style.fontWeight = "600";
                      el.style.lineHeight = "1.2";
                      el.style.willChange = "transform, opacity";
                      el.style.boxShadow = "0 4px 12px rgba(0,0,0,0.38)";
                    }
                    var dotEl = document.createElement("span");
                    if (dotEl.style) {
                      dotEl.style.width = "6px";
                      dotEl.style.height = "6px";
                      dotEl.style.borderRadius = "50%";
                      dotEl.style.flexShrink = "0";
                    }
                    var spanEl = document.createElement("span");
                    el.appendChild(dotEl);
                    el.appendChild(spanEl);
                    el._dot = dotEl;
                    el._span = spanEl;
                    labelLayer.appendChild(el);
                    labelElements[key] = el;
                  }
                  if (el._span) el._span.textContent = item.text;
                  if (el._dot && el._dot.style) el._dot.style.background = item.dotColor || item.color;
                  if (el.style) {
                    var depthFade = clamp(1.14 - item.depth / Math.max(4, camera.distance * 2.5), 0.55, 1.0);
                    el.style.display = "inline-flex";
                    el.style.fontSize = (item.fontSize || 11.5) + "px";
                    el.style.color = item.color;
                    el.style.background = item.background || "rgba(13,19,30,0.86)";
                    el.style.border = "1px solid " + (item.borderColor || "rgba(159,176,199,0.34)");
                    el.style.opacity = String(Math.round(depthFade * (item.opacity != null ? item.opacity : 1) * 100) / 100);
                    el.style.transform = "translate(-50%, -50%) translate3d(" +
                      (Math.round(item.x * 10) / 10) + "px," +
                      (Math.round(item.y * 10) / 10) + "px,0)";
                  }
                }
                for (var k in labelElements) {
                  if (!activeKeys[k] && labelElements[k] && labelElements[k].style) {
                    labelElements[k].style.display = "none";
                  }
                }
              }

              // --- WebGL Mesh Buffer Helpers ---
              function ensureNodeGLBuffers(node, compiled, isDynamic) {
                var gl = glState.gl;
                var usage = isDynamic ? gl.DYNAMIC_DRAW : gl.STATIC_DRAW;
                if (!node._gl) {
                  node._gl = {
                    posBuf: gl.createBuffer(),
                    normBuf: gl.createBuffer(),
                    colBuf: compiled.colors ? gl.createBuffer() : null,
                    wireBuf: gl.createBuffer(),
                    vertexCount: 0,
                    wireVertexCount: 0,
                    center: compiled.center,
                    hasVertexColors: !!compiled.colors
                  };
                }
                var g = node._gl;
                gl.bindBuffer(gl.ARRAY_BUFFER, g.posBuf);
                gl.bufferData(gl.ARRAY_BUFFER, compiled.positions, usage);
                gl.bindBuffer(gl.ARRAY_BUFFER, g.normBuf);
                gl.bufferData(gl.ARRAY_BUFFER, compiled.normals, usage);
                if (compiled.colors) {
                  if (!g.colBuf) g.colBuf = gl.createBuffer();
                  gl.bindBuffer(gl.ARRAY_BUFFER, g.colBuf);
                  gl.bufferData(gl.ARRAY_BUFFER, compiled.colors, usage);
                  g.hasVertexColors = true;
                } else {
                  g.hasVertexColors = false;
                }
                gl.bindBuffer(gl.ARRAY_BUFFER, g.wireBuf);
                gl.bufferData(gl.ARRAY_BUFFER, compiled.wirePositions, usage);
                g.vertexCount = compiled.vertexCount;
                g.wireVertexCount = compiled.wireVertexCount;
                g.center = compiled.center;
                node._gpuDirty = false;
                return g;
              }

              function renderFrameWebGL(t, cam, entries) {
                var gl = glState.gl;
                var mLoc = glState.meshLoc;
                var lLoc = glState.lineLoc;

                gl.viewport(0, 0, canvas.width, canvas.height);
                if (background === "transparent") {
                  gl.clearColor(0, 0, 0, 0);
                } else {
                  var bg = parseColor(background, PALETTE.bg);
                  gl.clearColor(bg[0] / 255, bg[1] / 255, bg[2] / 255, bg[3]);
                }
                gl.depthMask(true);
                gl.enable(gl.DEPTH_TEST);
                gl.depthFunc(gl.LEQUAL);
                gl.enable(gl.BLEND);
                gl.blendFunc(gl.SRC_ALPHA, gl.ONE_MINUS_SRC_ALPHA);
                gl.clear(gl.COLOR_BUFFER_BIT | gl.DEPTH_BUFFER_BIT);

                var opaqueQueue = [];
                var translucentQueue = [];
                var lineQueue = [];
                var postLineQueue = [];
                var labelItems = [];
                var coneQueue = [];

                var identityMat = mat4Identity();
                var buildLayout = computeBuildLayout(entries);

                for (var ei = 0; ei < entries.length; ei++) {
                  var entry = entries[ei];
                  var node = entry.node;
                  var wm = entry.worldMat;
                  var bs = computeBuildState(node, t, buildLayout);
                  if (!bs.visible) continue;
                  var style = node.style || sceneStyle;
                  var isGlass = style === "glass";

                  if (node.type === "mesh") {
                    if (!node._gl) {
                      var compiled = compileMeshBuffers(node.mesh.verts, node.mesh.faces, null, node.mesh.creaseCos);
                      ensureNodeGLBuffers(node, compiled, false);
                    }
                    var drawWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, node._gl.center) : wm;
                    var effOpacity = node.opacity * bs.solidAlphaFactor;
                    var worldCenter = mat4TransformPoint(drawWM, node._gl.center);
                    var viewDepth = dot3(sub3(worldCenter, cam.eye), cam.forward);
                    var meshJob = {
                      node: node,
                      glBuf: node._gl,
                      worldMat: drawWM,
                      style: style,
                      isGlass: isGlass,
                      useVertexColor: false,
                      effectiveOpacity: effOpacity,
                      build: bs,
                      depth: viewDepth
                    };
                    if (isGlass || effOpacity < 0.99) translucentQueue.push(meshJob);
                    else opaqueQueue.push(meshJob);
                  } else if (node.type === "surface") {
                    var surf = evaluateSurface(node, t);
                    if (!node._gl || node._gpuDirty) {
                      var surfCompiled = compileMeshBuffers(
                        surf.verts,
                        surf.faces,
                        node.colorMode === "height" ? surf.vertColors : null,
                        -1
                      );
                      ensureNodeGLBuffers(node, surfCompiled, node.animated);
                    }
                    var sDrawWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, node._gl.center) : wm;
                    var sEffOpacity = node.opacity * bs.solidAlphaFactor;
                    var sCenter = mat4TransformPoint(sDrawWM, node._gl.center);
                    var sDepth = dot3(sub3(sCenter, cam.eye), cam.forward);
                    var surfJob = {
                      node: node,
                      glBuf: node._gl,
                      worldMat: sDrawWM,
                      style: style,
                      isGlass: isGlass,
                      useVertexColor: node.colorMode === "height" && node._gl.hasVertexColors,
                      effectiveOpacity: sEffOpacity,
                      build: bs,
                      depth: sDepth
                    };
                    if (isGlass || sEffOpacity < 0.99) translucentQueue.push(surfJob);
                    else opaqueQueue.push(surfJob);
                  } else if (node.type === "grid") {
                    var half = node.size * 0.5;
                    var divs = node.divisions;
                    var step = node.size / divs;
                    var gy = node.y;
                    var gWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, [0, gy, 0]) : wm;
                    var gOpacity = node.opacity * bs.solidAlphaFactor;
                    var regPts = [];
                    var accPts = [];
                    for (var gi = 0; gi <= divs; gi++) {
                      var coord = -half + gi * step;
                      var targetArr = Math.abs(coord) < 1e-5 ? accPts : regPts;
                      targetArr.push(coord, gy, -half, coord, gy, half);
                      targetArr.push(-half, gy, coord, half, gy, coord);
                    }
                    if (regPts.length > 0) {
                      var rc = parseColor(node.color, "rgba(159,176,199,0.22)");
                      lineQueue.push({
                        positions: new Float32Array(regPts),
                        worldMat: gWM,
                        color: [rc[0] / 255, rc[1] / 255, rc[2] / 255, rc[3] * gOpacity]
                      });
                    }
                    if (accPts.length > 0) {
                      var ac = parseColor(node.accentColor, "rgba(159,176,199,0.42)");
                      lineQueue.push({
                        positions: new Float32Array(accPts),
                        worldMat: gWM,
                        color: [ac[0] / 255, ac[1] / 255, ac[2] / 255, ac[3] * gOpacity]
                      });
                    }
                  } else if (node.type === "axes") {
                    var axisDefs = [
                      { dir: [1, 0, 0], color: PALETTE.coral, label: node.labels ? node.labels[0] : null },
                      { dir: [0, 1, 0], color: PALETTE.green, label: node.labels ? node.labels[1] : null },
                      { dir: [0, 0, 1], color: PALETTE.blue, label: node.labels ? node.labels[2] : null }
                    ];
                    var alen = node.length * bs.scaleFactor;
                    var aOpacity = node.opacity * bs.solidAlphaFactor;
                    var originW = mat4TransformPoint(wm, [0, 0, 0]);
                    for (var ai = 0; ai < axisDefs.length; ai++) {
                      var ad = axisDefs[ai];
                      var tipW = mat4TransformPoint(wm, mul3(ad.dir, alen));
                      var startW = node.showNegative ? mat4TransformPoint(wm, mul3(ad.dir, -alen)) : originW;
                      var axisDelta = sub3(tipW, originW);
                      var axisDir = norm3(axisDelta);
                      var headLen = Math.min(0.28, alen * 0.14);
                      var coneBase = sub3(tipW, mul3(axisDir, headLen));
                      var adRgb = parseColor(ad.color, PALETTE.white);
                      lineQueue.push({
                        positions: new Float32Array([startW[0], startW[1], startW[2], coneBase[0], coneBase[1], coneBase[2]]),
                        worldMat: identityMat,
                        color: [adRgb[0] / 255, adRgb[1] / 255, adRgb[2] / 255, aOpacity]
                      });
                      if (headLen > 1e-4) {
                        coneQueue.push({
                          worldMat: mat4BasisFromAxis(coneBase, axisDir, headLen * 0.38, headLen),
                          color: [adRgb[0] / 255, adRgb[1] / 255, adRgb[2] / 255],
                          opacity: aOpacity
                        });
                      }
                      if (ad.label && bs.p > 0.35) {
                        var lPos = add3(tipW, mul3(axisDir, 0.25));
                        var lp = projectPoint(lPos, cam);
                        if (lp) {
                          labelItems.push({
                            key: "axis-" + node.id + "-" + ai,
                            x: lp[0],
                            y: lp[1],
                            depth: lp[2],
                            text: ad.label,
                            color: ad.color,
                            dotColor: ad.color,
                            borderColor: rgbaStr(adRgb[0], adRgb[1], adRgb[2], 0.45),
                            background: "rgba(13,19,30,0.86)",
                            fontSize: 11,
                            opacity: aOpacity
                          });
                        }
                      }
                    }
                  } else if (node.type === "vector") {
                    var vFrom = mat4TransformPoint(wm, node.from);
                    var vFullTo = mat4TransformPoint(wm, node.to);
                    var vTo = bs.segmentProgress < 0.999 ? lerp3(vFrom, vFullTo, bs.segmentProgress) : vFullTo;
                    var vDelta = sub3(vTo, vFrom);
                    var vLen = len3(vDelta);
                    if (vLen > 1e-5) {
                      var vDir = mul3(vDelta, 1 / vLen);
                      var vFullLen = len3(sub3(vFullTo, vFrom));
                      var hLen = node.headLength != null ? node.headLength : clamp(vFullLen * 0.18, 0.16, 0.36);
                      var hRad = node.headRadius != null ? node.headRadius : Math.max(node.radius * 1.9, hLen * 0.36);
                      var headScale = bs.segmentProgress > 0.15 ? clamp((bs.segmentProgress - 0.15) / 0.85, 0.05, 1) : 0;
                      var curHLen = Math.min(vLen, hLen * headScale);
                      var curHRad = hRad * headScale;
                      var vConeBase = headScale > 0 ? sub3(vTo, mul3(vDir, curHLen)) : vTo;
                      var vOpacity = node.opacity * bs.solidAlphaFactor;
                      var vRgb = parseColor(node.color, PALETTE.amber);
                      lineQueue.push({
                        positions: new Float32Array([vFrom[0], vFrom[1], vFrom[2], vConeBase[0], vConeBase[1], vConeBase[2]]),
                        worldMat: identityMat,
                        color: [vRgb[0] / 255, vRgb[1] / 255, vRgb[2] / 255, vOpacity]
                      });
                      if (headScale > 0 && curHLen > 1e-4) {
                        coneQueue.push({
                          worldMat: mat4BasisFromAxis(vConeBase, vDir, curHRad, curHLen),
                          color: [vRgb[0] / 255, vRgb[1] / 255, vRgb[2] / 255],
                          opacity: vOpacity
                        });
                      }
                      if (node.label && bs.labelAlphaFactor > 0.01) {
                        var vlPt = add3(vTo, mul3(vDir, 0.24));
                        var vlp = projectPoint(vlPt, cam);
                        if (vlp) {
                          var vlOp = node.opacity * bs.labelAlphaFactor;
                          var vColStr = rgbaStr(vRgb[0], vRgb[1], vRgb[2], vlOp);
                          labelItems.push({
                            key: "vec-" + node.id,
                            x: vlp[0],
                            y: vlp[1] - 6,
                            depth: vlp[2],
                            text: node.label,
                            color: vColStr,
                            dotColor: vColStr,
                            borderColor: rgbaStr(vRgb[0], vRgb[1], vRgb[2], 0.45),
                            background: "rgba(13,19,30,0.86)",
                            fontSize: 11.5,
                            opacity: vlOp
                          });
                        }
                      }
                    }
                  } else if (node.type === "curve3d") {
                    var cPts = [];
                    if (node.fn) {
                      for (var ci = 0; ci <= node.segments; ci++) {
                        try {
                          var pt = node.fn(ci / node.segments, t);
                          if (pt) cPts.push(vec3(pt));
                        } catch (_) {}
                      }
                    } else {
                      cPts = node.points;
                    }
                    if (cPts.length >= 2) {
                      var segCount = node.closed ? cPts.length : (cPts.length - 1);
                      var drawLimit = bs.segmentProgress < 0.999 ? (segCount * bs.segmentProgress) : segCount;
                      var fullSegs = Math.floor(drawLimit);
                      var partialFrac = drawLimit - fullSegs;
                      var cArr = [];
                      for (var si = 0; si < Math.min(segCount, fullSegs); si++) {
                        if (node.dashed && (si & 1) === 1) continue;
                        var aPt = cPts[si];
                        var bPt = cPts[(si + 1) % cPts.length];
                        cArr.push(aPt[0], aPt[1], aPt[2], bPt[0], bPt[1], bPt[2]);
                      }
                      if (fullSegs < segCount && partialFrac > 0.001 && !(node.dashed && (fullSegs & 1) === 1)) {
                        var pStart = cPts[fullSegs];
                        var pNext = cPts[(fullSegs + 1) % cPts.length];
                        var pTip = lerp3(pStart, pNext, partialFrac);
                        cArr.push(pStart[0], pStart[1], pStart[2], pTip[0], pTip[1], pTip[2]);
                      }
                      if (cArr.length > 0) {
                        var cRgb = parseColor(node.color, PALETTE.blue);
                        lineQueue.push({
                          positions: new Float32Array(cArr),
                          worldMat: wm,
                          color: [cRgb[0] / 255, cRgb[1] / 255, cRgb[2] / 255, node.opacity * bs.solidAlphaFactor]
                        });
                      }
                    }
                  } else if (node.type === "label3d") {
                    if (node.text) {
                      var wPos = mat4TransformPoint(wm, [0, 0, 0]);
                      var projL = projectPoint(wPos, cam);
                      if (projL) {
                        var lRgb = parseColor(node.color, PALETTE.white);
                        var lColStr = rgbaStr(lRgb[0], lRgb[1], lRgb[2], 1);
                        labelItems.push({
                          key: "lbl-" + node.id,
                          x: projL[0] + (node.offset ? node.offset[0] : 0),
                          y: projL[1] + (node.offset ? node.offset[1] : 0) + bs.labelSlideY,
                          depth: projL[2],
                          text: node.text,
                          color: lColStr,
                          dotColor: lColStr,
                          borderColor: node.borderColor || rgbaStr(lRgb[0], lRgb[1], lRgb[2], 0.42),
                          background: node.background || "rgba(13,19,30,0.86)",
                          fontSize: node.fontSize || 11.5,
                          opacity: node.opacity * bs.labelAlphaFactor
                        });
                      }
                    }
                  }
                }

                // Shared per-frame mesh shader uniforms
                function bindMeshProgram() {
                  gl.useProgram(glState.meshProg);
                  gl.uniformMatrix4fv(mLoc.uViewProj, false, cam.viewProj);
                  gl.uniform3fv(mLoc.uEyePos, cam.eye);
                  gl.uniform3fv(mLoc.uKeyDir, lightKey);
                  gl.uniform3fv(mLoc.uFillDir, lightFill);
                  gl.uniform3f(mLoc.uFogColor, FOG_RGB[0] / 255, FOG_RGB[1] / 255, FOG_RGB[2] / 255);
                  gl.uniform1f(mLoc.uFogStart, camera.distance * 0.65);
                  gl.uniform1f(mLoc.uFogSpan, camera.distance * 2.4);
                  gl.uniform1f(mLoc.uFogEnabled, fogEnabled ? 1.0 : 0.0);
                }

                var totalTriangles = 0;
                var totalStrokes = 0;
                var opaqueDraws = 0;
                var translucentDraws = 0;

                function flushLines(queue) {
                  if (!queue || queue.length === 0) return;
                  gl.useProgram(glState.lineProg);
                  gl.depthMask(false);
                  gl.disable(gl.CULL_FACE);
                  gl.uniformMatrix4fv(lLoc.uViewProj, false, cam.viewProj);
                  if (mLoc.aNormal >= 0 && mLoc.aNormal !== lLoc.aPos) gl.disableVertexAttribArray(mLoc.aNormal);
                  if (mLoc.aColor >= 0 && mLoc.aColor !== lLoc.aPos) gl.disableVertexAttribArray(mLoc.aColor);
                  for (var li = 0; li < queue.length; li++) {
                    var lj = queue[li];
                    var vCount = lj.vertexCount || 0;
                    if (lj.glBuf) {
                      gl.bindBuffer(gl.ARRAY_BUFFER, lj.glBuf);
                    } else if (lj.positions && lj.positions.length >= 6) {
                      gl.bindBuffer(gl.ARRAY_BUFFER, glState.lineDynBuf);
                      gl.bufferData(gl.ARRAY_BUFFER, lj.positions, gl.DYNAMIC_DRAW);
                      vCount = lj.positions.length / 3;
                    } else {
                      continue;
                    }
                    gl.enableVertexAttribArray(lLoc.aPos);
                    gl.vertexAttribPointer(lLoc.aPos, 3, gl.FLOAT, false, 0, 0);
                    gl.uniformMatrix4fv(lLoc.uModel, false, lj.worldMat);
                    gl.uniform4f(lLoc.uColor, lj.color[0], lj.color[1], lj.color[2], lj.color[3]);
                    gl.drawArrays(gl.LINES, 0, vCount);
                    totalStrokes += vCount / 2;
                  }
                }

                function drawMeshJob(job, isTranslucentPass) {
                  var n = job.node;
                  var g = job.glBuf;
                  if (!g || g.vertexCount <= 0) return;

                  var wireOnly = n.wireframe && n.type !== "surface" && !job.isGlass;
                  var rgb = colorToGL3(n.color, PALETTE.blue);
                  var emRgb = n.emissive ? colorToGL3(n.emissive, "#000000") : [0, 0, 0];
                  var effOpacity = job.effectiveOpacity != null ? job.effectiveOpacity : n.opacity;
                  var bs = job.build || FULL_BUILD_STATE;

                  if (!wireOnly && effOpacity > 0.004) {
                    gl.uniformMatrix4fv(mLoc.uModel, false, job.worldMat);
                    gl.uniformMatrix3fv(mLoc.uNormalMat, false, mat4NormalMatrix3(job.worldMat));
                    gl.uniform3f(mLoc.uBaseColor, rgb[0], rgb[1], rgb[2]);
                    gl.uniform1f(mLoc.uUseVertexColor, job.useVertexColor ? 1.0 : 0.0);
                    gl.uniform1f(mLoc.uOpacity, effOpacity);
                    gl.uniform1f(mLoc.uMetalness, n.metalness);
                    gl.uniform1f(mLoc.uRoughness, n.roughness);
                    gl.uniform3f(mLoc.uEmissive, emRgb[0], emRgb[1], emRgb[2]);
                    gl.uniform1f(mLoc.uEmissiveIntensity, n.emissiveIntensity * bs.solidAlphaFactor);
                    gl.uniform1f(mLoc.uIsGlass, job.isGlass ? 1.0 : 0.0);

                    gl.bindBuffer(gl.ARRAY_BUFFER, g.posBuf);
                    gl.enableVertexAttribArray(mLoc.aPos);
                    gl.vertexAttribPointer(mLoc.aPos, 3, gl.FLOAT, false, 0, 0);

                    gl.bindBuffer(gl.ARRAY_BUFFER, g.normBuf);
                    gl.enableVertexAttribArray(mLoc.aNormal);
                    gl.vertexAttribPointer(mLoc.aNormal, 3, gl.FLOAT, false, 0, 0);

                    if (mLoc.aColor >= 0) {
                      if (job.useVertexColor && g.colBuf) {
                        gl.bindBuffer(gl.ARRAY_BUFFER, g.colBuf);
                        gl.enableVertexAttribArray(mLoc.aColor);
                        gl.vertexAttribPointer(mLoc.aColor, 3, gl.FLOAT, false, 0, 0);
                      } else {
                        gl.disableVertexAttribArray(mLoc.aColor);
                        if (typeof gl.vertexAttrib3f === "function") {
                          gl.vertexAttrib3f(mLoc.aColor, rgb[0], rgb[1], rgb[2]);
                        }
                      }
                    }

                    if (isTranslucentPass) {
                      if (n.doubleSided) {
                        gl.disable(gl.CULL_FACE);
                        gl.drawArrays(gl.TRIANGLES, 0, g.vertexCount);
                      } else {
                        // Draw interior back faces first, then exterior front faces for clean cutaway glass
                        gl.enable(gl.CULL_FACE);
                        gl.cullFace(gl.FRONT);
                        gl.drawArrays(gl.TRIANGLES, 0, g.vertexCount);
                        gl.cullFace(gl.BACK);
                        gl.drawArrays(gl.TRIANGLES, 0, g.vertexCount);
                      }
                      translucentDraws++;
                    } else {
                      if (n.doubleSided) gl.disable(gl.CULL_FACE);
                      else {
                        gl.enable(gl.CULL_FACE);
                        gl.cullFace(gl.BACK);
                      }
                      gl.drawArrays(gl.TRIANGLES, 0, g.vertexCount);
                      opaqueDraws++;
                    }
                    totalTriangles += g.vertexCount / 3;
                  }

                  var targetLines = isTranslucentPass ? postLineQueue : lineQueue;
                  if ((n.wireframe || job.style === "sketchy" || job.isGlass) && g.wireVertexCount > 0) {
                    var baseEdgeScale = n.wireframe ? (bs.p < 1 ? clamp(bs.p * 1.6, 0.15, 1) : 1) : bs.solidAlphaFactor;
                    var edgeAlpha = n.wireframe
                      ? clamp(n.opacity * baseEdgeScale * (n.type === "surface" ? 0.22 : 0.85), 0.10, 0.92)
                      : (job.isGlass ? clamp(effOpacity * 0.42, 0.08, 0.72) : clamp(effOpacity * 0.65, 0.12, 0.85));
                    targetLines.push({
                      glBuf: g.wireBuf,
                      vertexCount: g.wireVertexCount,
                      worldMat: job.worldMat,
                      color: n.type === "surface"
                        ? [0.91, 0.93, 0.96, edgeAlpha]
                        : [clamp(rgb[0] * 1.2, 0, 1), clamp(rgb[1] * 1.2, 0, 1), clamp(rgb[2] * 1.2, 0, 1), edgeAlpha]
                    });
                  }
                  if (bs.wireAlpha > 0.01 && g.wireVertexCount > 0) {
                    var bpCol = blueprintGLColor(rgb);
                    postLineQueue.push({
                      glBuf: g.wireBuf,
                      vertexCount: g.wireVertexCount,
                      worldMat: job.worldMat,
                      color: [bpCol[0], bpCol[1], bpCol[2], clamp(bs.wireAlpha, 0, 0.95)]
                    });
                  }
                }

                // PASS 1: Opaque meshes (depth writes ON)
                bindMeshProgram();
                gl.depthMask(true);
                for (var oi = 0; oi < opaqueQueue.length; oi++) {
                  drawMeshJob(opaqueQueue[oi], false);
                }

                // Unit cones for axes & vectors (opaque)
                if (coneQueue.length > 0) {
                  var uc = glState.unitCone;
                  gl.enable(gl.CULL_FACE);
                  gl.cullFace(gl.BACK);
                  gl.bindBuffer(gl.ARRAY_BUFFER, uc.posBuf);
                  gl.enableVertexAttribArray(mLoc.aPos);
                  gl.vertexAttribPointer(mLoc.aPos, 3, gl.FLOAT, false, 0, 0);
                  gl.bindBuffer(gl.ARRAY_BUFFER, uc.normBuf);
                  gl.enableVertexAttribArray(mLoc.aNormal);
                  gl.vertexAttribPointer(mLoc.aNormal, 3, gl.FLOAT, false, 0, 0);
                  if (mLoc.aColor >= 0) gl.disableVertexAttribArray(mLoc.aColor);
                  gl.uniform1f(mLoc.uUseVertexColor, 0.0);
                  gl.uniform1f(mLoc.uMetalness, 0.25);
                  gl.uniform1f(mLoc.uRoughness, 0.35);
                  gl.uniform3f(mLoc.uEmissive, 0, 0, 0);
                  gl.uniform1f(mLoc.uEmissiveIntensity, 0);
                  gl.uniform1f(mLoc.uIsGlass, 0.0);
                  for (var q = 0; q < coneQueue.length; q++) {
                    var cj = coneQueue[q];
                    gl.uniformMatrix4fv(mLoc.uModel, false, cj.worldMat);
                    gl.uniformMatrix3fv(mLoc.uNormalMat, false, mat4NormalMatrix3(cj.worldMat));
                    gl.uniform3f(mLoc.uBaseColor, cj.color[0], cj.color[1], cj.color[2]);
                    gl.uniform1f(mLoc.uOpacity, cj.opacity);
                    gl.drawArrays(gl.TRIANGLES, 0, uc.vertexCount);
                    opaqueDraws++;
                    totalTriangles += uc.vertexCount / 3;
                  }
                }

                // Line / Wireframe Pass for opaque geometry & axes/grid/curves
                flushLines(lineQueue);

                // PASS 2: Translucent / Cutaway / Glass / Assembling meshes (depth write OFF, sorted back-to-front)
                if (translucentQueue.length > 0) {
                  translucentQueue.sort(function(a, b) {
                    return b.depth - a.depth;
                  });
                  bindMeshProgram();
                  gl.depthMask(false);
                  for (var ti = 0; ti < translucentQueue.length; ti++) {
                    drawMeshJob(translucentQueue[ti], true);
                  }
                }

                // Blueprint wireframe & translucent-edge overlay pass
                flushLines(postLineQueue);

                gl.depthMask(true);

                // PASS 3: Projected HTML 3D callout labels & assembly progress pill
                syncDOMLabels(labelItems);
                syncBuildPill(computeBuildProgress(t, entries, buildLayout));

                scene.lastFrameStats = {
                  renderer: "webgl",
                  polygons: Math.round(totalTriangles),
                  triangles: Math.round(totalTriangles),
                  strokes: Math.round(totalStrokes),
                  labels: labelItems.length,
                  opaqueDraws: opaqueDraws,
                  translucentDraws: translucentDraws,
                  width: width,
                  height: height
                };
                return scene.lastFrameStats;
              }

              // --- Canvas2D Fallback Renderer ---
              function shadeColor2D(baseRGB, normal, worldCenter, cam, style, node, opacityOverride, emissiveScale) {
                var viewDir = norm3(sub3(cam.eye, worldCenter));
                var nd = dot3(normal, viewDir);
                var n = nd < 0 ? [-normal[0], -normal[1], -normal[2]] : normal;
                var diff = Math.max(0, dot3(n, lightKey));
                var rim = Math.max(0, dot3(n, lightRim));
                var halfV = norm3(add3(lightKey, viewDir));
                var shininess = 10 + (1 - node.roughness) * 54;
                var spec = Math.pow(Math.max(0, dot3(n, halfV)), shininess) * (style === "glass" ? 0.55 : (0.24 + node.metalness * 0.42));
                var light = 0.28 + diff * 0.72;
                var r = baseRGB[0] * light + RIM_RGB[0] * rim * 0.22 + (255 * (1 - node.metalness) + baseRGB[0] * node.metalness) * spec;
                var g = baseRGB[1] * light + RIM_RGB[1] * rim * 0.22 + (255 * (1 - node.metalness) + baseRGB[1] * node.metalness) * spec;
                var b = baseRGB[2] * light + RIM_RGB[2] * rim * 0.22 + (255 * (1 - node.metalness) + baseRGB[2] * node.metalness) * spec;

                var emScale = emissiveScale != null ? emissiveScale : 1;
                if (node.emissive && node.emissiveIntensity > 0 && emScale > 0) {
                  var em = parseColor(node.emissive, "#000000");
                  r += em[0] * node.emissiveIntensity * emScale;
                  g += em[1] * node.emissiveIntensity * emScale;
                  b += em[2] * node.emissiveIntensity * emScale;
                }

                if (fogEnabled) {
                  var d = len3(sub3(worldCenter, cam.eye));
                  var fogK = clamp((d - camera.distance * 0.65) / (camera.distance * 2.4), 0, 0.42);
                  r = r + (FOG_RGB[0] - r) * fogK;
                  g = g + (FOG_RGB[1] - g) * fogK;
                  b = b + (FOG_RGB[2] - b) * fogK;
                }

                var baseOpacity = opacityOverride != null ? opacityOverride : node.opacity;
                var alpha = baseOpacity * (baseRGB[3] != null ? baseRGB[3] : 1);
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

              function computeVertsCenter(verts) {
                if (!verts || verts.length === 0) return [0, 0, 0];
                var cx = 0, cy = 0, cz = 0;
                for (var i = 0; i < verts.length; i++) {
                  cx += verts[i][0]; cy += verts[i][1]; cz += verts[i][2];
                }
                return [cx / verts.length, cy / verts.length, cz / verts.length];
              }

              function pushMeshItems2D(drawList, worldVerts, faces, faceColors, node, cam, styleOverride, buildState, forceSolid) {
                var style = styleOverride || node.style || sceneStyle;
                var isGlass = style === "glass";
                var bs = buildState || FULL_BUILD_STATE;
                var wireFlag = forceSolid ? false : !!node.wireframe;
                var blueprintActive = bs.wireAlpha > 0.01;
                var doubleSided = node.doubleSided || isGlass || wireFlag || blueprintActive;
                var defaultRGB = parseColor(node.color, PALETTE.blue);
                var effOpacity = node.opacity * bs.solidAlphaFactor;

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
                  var fillStyle = (wireFlag && !isGlass) || effOpacity <= 0.004
                    ? null
                    : shadeColor2D(rgb, normal, center, cam, style, node, effOpacity, bs.solidAlphaFactor);

                  var strokeStyle;
                  var strokeWidth;
                  if (blueprintActive) {
                    strokeStyle = blueprint2DColor(rgb, clamp(bs.wireAlpha, 0, 0.92));
                    strokeWidth = 1.2;
                  } else {
                    var edgeAlpha = wireFlag
                      ? clamp(node.opacity * (bs.p < 1 ? clamp(bs.p * 1.6, 0.15, 1) : 1) * 0.85, 0.12, 1)
                      : (isGlass ? clamp(effOpacity * 0.65, 0.08, 0.85) : (style === "sketchy" ? clamp(effOpacity * 0.78, 0.12, 0.9) : 0.14 * effOpacity));
                    strokeStyle = (wireFlag || isGlass || style === "sketchy")
                      ? rgbaStr(rgb[0] * 1.15, rgb[1] * 1.15, rgb[2] * 1.15, edgeAlpha)
                      : rgbaStr(232, 237, 245, edgeAlpha);
                    strokeWidth = style === "sketchy" ? 1.15 : (wireFlag ? 1.05 : 0.75);
                  }

                  drawList.push({
                    kind: "poly",
                    depth: zSum / ppts.length,
                    pts: ppts,
                    fill: fillStyle,
                    stroke: strokeStyle,
                    lineWidth: strokeWidth,
                    style: blueprintActive ? "shaded" : style,
                    seed: node.id * 997 + fi * 31
                  });
                }
              }

              function pushLineItem2D(drawList, wp0, wp1, colorStr, lineWidth, dashed, cam, seed, style) {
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

              function renderFrameCanvas2D(t, cam, entries) {
                if (typeof ctx.setTransform === "function") {
                  ctx.setTransform(dpr, 0, 0, dpr, 0, 0);
                }
                if (background === "transparent") {
                  ctx.clearRect(0, 0, width, height);
                } else {
                  ctx.fillStyle = background;
                  ctx.fillRect(0, 0, width, height);
                }

                var drawList = [];
                var domLabels = [];
                var buildLayout = computeBuildLayout(entries);

                function pushLabel2D(key, wp, text, colorStr, bgStr, borderStr, fontSize, offset, opacity) {
                  if (!text) return;
                  var pp = projectPoint(wp, cam);
                  if (!pp) return;
                  var x = pp[0] + (offset ? offset[0] : 0);
                  var y = pp[1] + (offset ? offset[1] : 0);
                  if (labelLayer) {
                    domLabels.push({
                      key: key,
                      x: x,
                      y: y,
                      depth: pp[2],
                      text: text,
                      color: colorStr,
                      dotColor: colorStr,
                      background: bgStr,
                      borderColor: borderStr,
                      fontSize: fontSize || 11.5,
                      opacity: opacity != null ? opacity : 1
                    });
                  } else {
                    drawList.push({
                      kind: "label",
                      depth: pp[2] - 0.08,
                      x: x,
                      y: y,
                      text: text,
                      color: colorStr,
                      background: bgStr,
                      borderColor: borderStr,
                      fontSize: fontSize || 11.5
                    });
                  }
                }

                for (var ni = 0; ni < entries.length; ni++) {
                  var node = entries[ni].node;
                  var wm = entries[ni].worldMat;
                  var bs = computeBuildState(node, t, buildLayout);
                  if (!bs.visible) continue;

                  if (node.type === "mesh") {
                    if (!node.mesh._center) node.mesh._center = computeVertsCenter(node.mesh.verts);
                    var drawWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, node.mesh._center) : wm;
                    var wVerts = [];
                    var srcVerts = node.mesh.verts;
                    for (var vi = 0; vi < srcVerts.length; vi++) {
                      wVerts.push(mat4TransformPoint(drawWM, srcVerts[vi]));
                    }
                    pushMeshItems2D(drawList, wVerts, node.mesh.faces, null, node, cam, null, bs, false);
                  } else if (node.type === "surface") {
                    var surf = evaluateSurface(node, t);
                    var surfCenter = surf._center || (surf._center = computeVertsCenter(surf.verts));
                    var sDrawWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, surfCenter) : wm;
                    var swVerts = [];
                    for (var svi = 0; svi < surf.verts.length; svi++) {
                      swVerts.push(mat4TransformPoint(sDrawWM, surf.verts[svi]));
                    }
                    var faceColors = null;
                    if (node.colorMode === "height") {
                      faceColors = [];
                      for (var sfi = 0; sfi < surf.faceHeights.length; sfi++) {
                        faceColors.push(heightGradientRGB(surf.faceHeights[sfi]));
                      }
                    }
                    pushMeshItems2D(drawList, swVerts, surf.faces, faceColors, node, cam, null, bs, true);
                    if (node.wireframe) {
                      var swAlpha = clamp(0.16 * bs.solidAlphaFactor + bs.wireAlpha * 0.45, 0.05, 0.72);
                      var swCol = bs.wireAlpha > 0.01
                        ? rgbaStr(88, 166, 255, swAlpha)
                        : rgbaStr(232, 237, 245, swAlpha);
                      for (var wfi = 0; wfi < surf.faces.length; wfi++) {
                        var wf = surf.faces[wfi];
                        pushLineItem2D(drawList, swVerts[wf[0]], swVerts[wf[1]], swCol, 0.7, false, cam, wfi, "shaded");
                        pushLineItem2D(drawList, swVerts[wf[1]], swVerts[wf[2]], swCol, 0.7, false, cam, wfi + 1, "shaded");
                      }
                    }
                  } else if (node.type === "grid") {
                    var half = node.size * 0.5;
                    var divs = node.divisions;
                    var step = node.size / divs;
                    var gy = node.y;
                    var gWM = bs.scaleFactor !== 1 ? mat4ScaleAround(wm, bs.scaleFactor, [0, gy, 0]) : wm;
                    var gOp = node.opacity * bs.solidAlphaFactor;
                    var gRegRgb = parseColor(node.color, "rgba(159,176,199,0.22)");
                    var gAccRgb = parseColor(node.accentColor, "rgba(159,176,199,0.42)");
                    var gRegStr = rgbaStr(gRegRgb[0], gRegRgb[1], gRegRgb[2], gRegRgb[3] * gOp);
                    var gAccStr = rgbaStr(gAccRgb[0], gAccRgb[1], gAccRgb[2], gAccRgb[3] * gOp);
                    for (var gi = 0; gi <= divs; gi++) {
                      var coord = -half + gi * step;
                      var isAxis = Math.abs(coord) < 1e-5;
                      var gCol = isAxis ? gAccStr : gRegStr;
                      var gW = isAxis ? 1.25 : 0.85;
                      var subSegs = Math.min(divs, 8);
                      for (var gs = 0; gs < subSegs; gs++) {
                        var t0 = -half + node.size * (gs / subSegs);
                        var t1 = -half + node.size * ((gs + 1) / subSegs);
                        pushLineItem2D(drawList, mat4TransformPoint(gWM, [coord, gy, t0]), mat4TransformPoint(gWM, [coord, gy, t1]), gCol, gW, false, cam, gi * 13 + gs, "shaded");
                        pushLineItem2D(drawList, mat4TransformPoint(gWM, [t0, gy, coord]), mat4TransformPoint(gWM, [t1, gy, coord]), gCol, gW, false, cam, gi * 29 + gs, "shaded");
                      }
                    }
                  } else if (node.type === "axes") {
                    var axisDefs = [
                      { dir: [1, 0, 0], color: PALETTE.coral, label: node.labels ? node.labels[0] : null },
                      { dir: [0, 1, 0], color: PALETTE.green, label: node.labels ? node.labels[1] : null },
                      { dir: [0, 0, 1], color: PALETTE.blue, label: node.labels ? node.labels[2] : null }
                    ];
                    var alen = node.length * bs.scaleFactor;
                    var aOp = node.opacity * bs.solidAlphaFactor;
                    var origin = mat4TransformPoint(wm, [0, 0, 0]);
                    for (var ai = 0; ai < axisDefs.length; ai++) {
                      var ad = axisDefs[ai];
                      var tip = mat4TransformPoint(wm, mul3(ad.dir, alen));
                      var startPt = node.showNegative ? mat4TransformPoint(wm, mul3(ad.dir, -alen)) : origin;
                      var headLen = Math.min(0.28, alen * 0.14);
                      var shaftEnd = sub3(tip, mul3(norm3(sub3(tip, origin)), headLen * 0.7));
                      var adRgb = parseColor(ad.color, PALETTE.white);
                      var adColStr = rgbaStr(adRgb[0], adRgb[1], adRgb[2], aOp);
                      pushLineItem2D(drawList, startPt, shaftEnd, adColStr, 2.0, false, cam, ai + 1, node.style || sceneStyle);
                      if (headLen > 1e-4) {
                        var cone = buildOrientedConeWorld(tip, sub3(tip, origin), headLen, headLen * 0.38, 10);
                        pushMeshItems2D(drawList, cone.verts, cone.faces, null, {
                          id: node.id * 10 + ai,
                          color: ad.color,
                          opacity: aOp,
                          metalness: 0.25,
                          roughness: 0.4,
                          emissive: null,
                          emissiveIntensity: 0,
                          wireframe: false,
                          doubleSided: false,
                          style: "shaded"
                        }, cam, "shaded", FULL_BUILD_STATE, true);
                      }
                      if (ad.label && bs.p > 0.35) {
                        var labelPos = add3(tip, mul3(norm3(sub3(tip, origin)), 0.25));
                        pushLabel2D("axis-" + node.id + "-" + ai, labelPos, ad.label, ad.color, "rgba(13,19,30,0.86)", ad.color, 11, [0, 0], aOp);
                      }
                    }
                  } else if (node.type === "vector") {
                    var vFrom = mat4TransformPoint(wm, node.from);
                    var vFullTo = mat4TransformPoint(wm, node.to);
                    var vTo = bs.segmentProgress < 0.999 ? lerp3(vFrom, vFullTo, bs.segmentProgress) : vFullTo;
                    var vDelta = sub3(vTo, vFrom);
                    var vLen = len3(vDelta);
                    if (vLen > 1e-5) {
                      var vDir = mul3(vDelta, 1 / vLen);
                      var vFullLen = len3(sub3(vFullTo, vFrom));
                      var hLen = node.headLength != null ? node.headLength : clamp(vFullLen * 0.18, 0.16, 0.36);
                      var hRad = node.headRadius != null ? node.headRadius : Math.max(node.radius * 1.9, hLen * 0.36);
                      var headScale = bs.segmentProgress > 0.15 ? clamp((bs.segmentProgress - 0.15) / 0.85, 0.05, 1) : 0;
                      var curHLen = Math.min(vLen, hLen * headScale);
                      var curHRad = hRad * headScale;
                      var vShaftEnd = headScale > 0 ? sub3(vTo, mul3(vDir, curHLen * 0.75)) : vTo;
                      var vOp = node.opacity * bs.solidAlphaFactor;
                      var vRgb = parseColor(node.color, PALETTE.amber);
                      var vColStr = rgbaStr(vRgb[0], vRgb[1], vRgb[2], vOp);
                      pushLineItem2D(drawList, vFrom, vShaftEnd, vColStr, node.width, false, cam, node.id, node.style || sceneStyle);
                      if (headScale > 0 && curHLen > 1e-4) {
                        var vCone = buildOrientedConeWorld(vTo, vDir, curHLen, curHRad, 12);
                        pushMeshItems2D(drawList, vCone.verts, vCone.faces, null, {
                          id: node.id,
                          color: node.color,
                          opacity: vOp,
                          metalness: 0.25,
                          roughness: 0.4,
                          emissive: null,
                          emissiveIntensity: 0,
                          wireframe: false,
                          doubleSided: false,
                          style: "shaded"
                        }, cam, "shaded", FULL_BUILD_STATE, true);
                      }
                      if (node.label && bs.labelAlphaFactor > 0.01) {
                        var vLabelPt = add3(vTo, mul3(vDir, 0.24));
                        var vlOp = node.opacity * bs.labelAlphaFactor;
                        var vlColStr = rgbaStr(vRgb[0], vRgb[1], vRgb[2], vlOp);
                        pushLabel2D("vec-" + node.id, vLabelPt, node.label, vlColStr, "rgba(13,19,30,0.86)", vlColStr, 11.5, [0, -6], vlOp);
                      }
                    }
                  } else if (node.type === "curve3d") {
                    var cPts = [];
                    if (node.fn) {
                      for (var ci = 0; ci <= node.segments; ci++) {
                        try {
                          var pt = node.fn(ci / node.segments, t);
                          if (pt) cPts.push(vec3(pt));
                        } catch (_) {}
                      }
                    } else {
                      cPts = node.points;
                    }
                    if (cPts.length >= 2) {
                      var cRgb = parseColor(node.color, PALETTE.blue);
                      var cCol = rgbaStr(cRgb[0], cRgb[1], cRgb[2], node.opacity * bs.solidAlphaFactor);
                      var count = node.closed ? cPts.length : cPts.length - 1;
                      var drawLimit = bs.segmentProgress < 0.999 ? (count * bs.segmentProgress) : count;
                      var fullSegs = Math.floor(drawLimit);
                      var partialFrac = drawLimit - fullSegs;
                      for (var si = 0; si < Math.min(count, fullSegs); si++) {
                        var pA = mat4TransformPoint(wm, cPts[si]);
                        var pB = mat4TransformPoint(wm, cPts[(si + 1) % cPts.length]);
                        pushLineItem2D(drawList, pA, pB, cCol, node.width, node.dashed, cam, node.id * 101 + si, node.style || sceneStyle);
                      }
                      if (fullSegs < count && partialFrac > 0.001) {
                        var pStart = mat4TransformPoint(wm, cPts[fullSegs]);
                        var pNext = mat4TransformPoint(wm, cPts[(fullSegs + 1) % cPts.length]);
                        var pTip = lerp3(pStart, pNext, partialFrac);
                        pushLineItem2D(drawList, pStart, pTip, cCol, node.width, node.dashed, cam, node.id * 101 + fullSegs, node.style || sceneStyle);
                      }
                    }
                  } else if (node.type === "label3d") {
                    var lp = mat4TransformPoint(wm, [0, 0, 0]);
                    var lRgb = parseColor(node.color, PALETTE.white);
                    var lOp = node.opacity * bs.labelAlphaFactor;
                    var lCol = rgbaStr(lRgb[0], lRgb[1], lRgb[2], lOp);
                    var bCol = node.borderColor || rgbaStr(lRgb[0], lRgb[1], lRgb[2], 0.42 * lOp);
                    var lOffset = node.offset ? [node.offset[0], node.offset[1] + bs.labelSlideY] : [0, -10 + bs.labelSlideY];
                    pushLabel2D("lbl-" + node.id, lp, node.text, lCol, node.background, bCol, node.fontSize, lOffset, lOp);
                  }
                }

                drawList.sort(function(a, b) {
                  return b.depth - a.depth;
                });

                var polyCount = 0;
                var strokeCount = 0;
                var labelCount = domLabels.length;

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

                if (labelLayer) {
                  syncDOMLabels(domLabels);
                }
                syncBuildPill(computeBuildProgress(t, entries, buildLayout));

                scene.lastFrameStats = {
                  renderer: "2d",
                  polygons: polyCount,
                  triangles: polyCount,
                  strokes: strokeCount,
                  labels: labelCount,
                  opaqueDraws: polyCount,
                  translucentDraws: 0,
                  width: width,
                  height: height
                };
                return scene.lastFrameStats;
              }

              scene.renderFrame = function(tSeconds) {
                if (disposed) return scene.lastFrameStats;
                var t = (tSeconds != null && isFinite(Number(tSeconds))) ? Number(tSeconds) : lastT;
                lastT = t;
                syncSize();
                var cam = buildCameraFrame();
                var entries = [];
                collectVisibleNodes(rootNodes, null, entries);
                if (glState) {
                  return renderFrameWebGL(t, cam, entries);
                }
                return renderFrameCanvas2D(t, cam, entries);
              };

              // Interactive orbit, pan, zoom, inertia damping, and double-click reset
              function onPointerDown(e) {
                if (!dragOrbitEnabled) return;
                dragging = true;
                dragPanning = !!(e.shiftKey || e.button === 2);
                autoRotatePausedByUser = true;
                velYaw = 0;
                velPitch = 0;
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

                if (dragPanning || e.shiftKey) {
                  var cam = buildCameraFrame();
                  var panScale = camera.distance * 0.0022;
                  camera.target[0] += (-cam.right[0] * dx + cam.up[0] * dy) * panScale;
                  camera.target[1] += (-cam.right[1] * dx + cam.up[1] * dy) * panScale;
                  camera.target[2] += (-cam.right[2] * dx + cam.up[2] * dy) * panScale;
                } else {
                  var dYaw = -dx * 0.0085;
                  var dPitch = dy * 0.0075;
                  camera.yaw += dYaw;
                  camera.pitch = clamp(camera.pitch + dPitch, -1.48, 1.48);
                  velYaw = dYaw * 16;
                  velPitch = dPitch * 16;
                }
                scene.renderFrame(lastT);
              }

              function onPointerUp(e) {
                if (!dragging) return;
                dragging = false;
                dragPanning = false;
                if (canvas.style) canvas.style.cursor = dragOrbitEnabled ? "grab" : "default";
                if (e && e.pointerId != null && typeof canvas.releasePointerCapture === "function") {
                  try { canvas.releasePointerCapture(e.pointerId); } catch (_) {}
                }
              }

              function onWheel(e) {
                if (!zoomEnabled) return;
                if (typeof e.preventDefault === "function") e.preventDefault();
                var dy = Number(e.deltaY) || 0;
                camera.distance = clamp(camera.distance * Math.exp(dy * 0.0012), 1.8, 28);
                scene.renderFrame(lastT);
              }

              function onContextMenu(e) {
                if (dragOrbitEnabled && e && typeof e.preventDefault === "function") {
                  e.preventDefault();
                }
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
                listen(canvas, "contextmenu", onContextMenu);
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
              if (typeof window !== "undefined" && window.__lcControl && typeof window.__lcControl._registerReplay === "function") {
                window.__lcControl._registerReplay(function() {
                  if (disposed) return;
                  if (initialProgressiveOption !== false && !isReduceMotionActive()) {
                    progressiveBuildEnabled = true;
                  }
                  lastT = 0;
                  hasLastT = false;
                  scene.renderFrame(0);
                });
              }

              function loop(virtualMs) {
                if (disposed) return;
                var t = (Number(virtualMs) || 0) * 0.001;
                var dt = hasLastT ? Math.max(0, Math.min(t - lastT, 0.1)) : 0;
                hasLastT = true;
                if (!dragging) {
                  if (Math.abs(velYaw) > 1e-4 || Math.abs(velPitch) > 1e-4) {
                    var damp = Math.exp(-dt * 8.5);
                    camera.yaw += velYaw * dt;
                    camera.pitch = clamp(camera.pitch + velPitch * dt, -1.48, 1.48);
                    velYaw *= damp;
                    velPitch *= damp;
                  } else if (autoRotateSpeed && !autoRotatePausedByUser) {
                    camera.yaw += autoRotateSpeed * dt;
                  }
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
                scene.clear();
                if (glState) {
                  try {
                    glState.gl.deleteBuffer(glState.unitCone.posBuf);
                    glState.gl.deleteBuffer(glState.unitCone.normBuf);
                    glState.gl.deleteBuffer(glState.lineDynBuf);
                    glState.gl.deleteProgram(glState.meshProg);
                    glState.gl.deleteProgram(glState.lineProg);
                  } catch (_) {}
                }
                if (labelLayer && labelLayer.parentNode) labelLayer.parentNode.removeChild(labelLayer);
                if (hudLayer && hudLayer.parentNode) hudLayer.parentNode.removeChild(hudLayer);
                if (buildPill && buildPill.parentNode) buildPill.parentNode.removeChild(buildPill);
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
